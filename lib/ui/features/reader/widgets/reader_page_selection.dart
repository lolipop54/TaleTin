part of '../views/reader_view.dart';

extension _ReaderPageSelection on _PageAreaState {
  /// 拖动点超出正文盒子上下沿时，算出要往前/往后跳几页（0 表示在盒子内）
  int _pageOffsetFor(Offset point, Size contentSize) {
    if (point.dy < 0) {
      return -(1 + (-point.dy / contentSize.height).ceil());
    }
    if (point.dy > contentSize.height) {
      return 1 + ((point.dy - contentSize.height) / contentSize.height).floor();
    }
    return 0;
  }

  /// 长按命中图片时结束这次手势的选文流程，其余位置沿用选文。
  Future<bool> _onLongPress(
    Offset localPosition,
    BoxConstraints area,
    Size contentSize, {
    required BuildContext viewportContext,
    bool extend = false,
  }) async {
    final request = extend ? _selectionRequest : ++_selectionRequest;
    // 手指可能在分词完成前已经开始移动。先从最初按下的字起选，再扩选。
    if (extend && await _startingSelection != true) return false;
    if (!mounted || request != _selectionRequest) return false;
    await ref.read(automaticReadingProvider(widget.bookId).notifier).discard();
    if (!mounted || !viewportContext.mounted || request != _selectionRequest) {
      return false;
    }
    final session = widget.session;
    final layout = session.layout;
    if (layout == null) return false;
    final info = readerInformation(
      context,
      ref,
      session,
      widget.settings.settings,
      widget.settings.theme,
      session.chapterIndex,
      session.chapterProgress,
    );
    // 起选位置与整页画布中的正文原点一致。
    final origin = layout.options.pageOrigin(
      area.biggest,
      top: info.top,
      bottom: info.bottom,
    );
    final engine = ref.read(readerEngineProvider);
    final point = localPosition - origin;
    final vm = ref.read(readerProvider.notifier);
    final state = ref.read(readerProvider);
    if (!extend &&
        session.isReady &&
        !_pageTurning &&
        !state.controlsVisible &&
        state.selection == null &&
        !ReaderDisplayTransition.isCovering(viewportContext) &&
        ref.read(imageViewingGestureProvider) ==
            ImageViewingGesture.longPress) {
      final contents = ref.read(chapterContentRepositoryProvider);
      final opened = await openPagedReaderImage(
        viewportContext,
        ref,
        session: session,
        layout: layout,
        pageIndex: session.pageIndex,
        origin: origin,
        point: point,
        resolveResource: (path) => contents.resourceAbsolutePath(
          widget.bookId,
          session.book.contentVersion,
          path,
        ),
        theme: widget.settings.theme,
        tap: false,
        viewImages: true,
      );
      if (opened || !mounted || request != _selectionRequest) return false;
    }
    // 还没起选，或现在这段选区是「点已有高亮」选出来的：都按新选文开始，
    // 不在旧高亮的范围上接着延伸（用户口径：改范围要重新选文字）
    if (state.selection == null || state.selectionFromMark) {
      if (extend) return false;
      final range = await engine.initialSelectionAtPoint(
        layout,
        session.pageIndex,
        point,
      );
      if (!mounted ||
          range == null ||
          request != _selectionRequest ||
          _pageTurning ||
          widget.session.layout != layout ||
          widget.session.pageIndex != session.pageIndex ||
          ref.read(readerProvider).controlsVisible ||
          ref.read(readerProvider).selection != state.selection) {
        return false;
      }
      vm.startSelection(range.start, range.end);
      return true;
    }
    // 横排沿上下边缘扩选。竖排向左选后页，向右选前页，每越过一个版心多选一页。
    final beyond = layout.page(session.pageIndex)?.vertical == null
        ? _pageOffsetFor(point, contentSize)
        : point.dx > contentSize.width
            ? -(point.dx / contentSize.width).floor()
            : point.dx < 0 ? 1 + (-point.dx / contentSize.width).floor() : 0;
    if (beyond != 0) {
      final target = (session.pageIndex + beyond)
          .clamp(0, math.max(0, layout.pageCount - 1))
          .toInt();
      final edge = pageEdgeLocator(
        layout: layout,
        pageIndex: target,
        atEnd: beyond > 0,
      );
      if (edge != null) vm.extendSelection(edge);
      return true;
    }
    final locator = engine.locatorAtPoint(layout, session.pageIndex, point);
    if (locator == null) return false;
    vm.extendSelection(locator);
    return true;
  }

  void _showNotice(String message) =>
      ref.read(readerProvider.notifier).showNotice(message);
}
