part of 'simplified_scroll_area.dart';

mixin _SimplifiedScrollTap on ConsumerState<SimplifiedScrollArea> {
  // 点击坐标以正文视口为原点。气泡需要从同一个视口换算到屏幕坐标。
  final _scrollViewportKey = GlobalKey();
  ScrollWindow get _window;
  ScrollResources get _resources;
  ReaderSessionNotifier get _session;
  ScrollSelection? _selectionModel();

  bool _contentLinkAt(Offset point) {
    if (!_window.isReady || !_window.controller.hasClients) return false;
    final selection = _selectionModel();
    if (selection == null) return false;
    return readerScrollHit(selection, point) != null;
  }

  Future<bool> _contentTap(Offset point) async {
    if (!_window.isReady || !_window.controller.hasClients) return true;
    final selection = _selectionModel();
    final hit = selection == null ? null : readerScrollHit(selection, point);
    if (hit?.image == true) return _openImageAt(hit!.anchor, tap: true);
    if (await _openImageAt(point, tap: true)) return true;
    return mounted ? _linkTap(point, selection, hit) : true;
  }

  Future<bool> _contentLongPress(Offset point) async {
    if (ref.read(imageViewingGestureProvider) !=
            ImageViewingGesture.longPress ||
        !_window.isReady ||
        !_window.controller.hasClients ||
        ReaderDisplayTransition.isCovering(context)) {
      return false;
    }
    return _openImageAt(point, tap: false);
  }

  Future<bool> _openImageAt(Offset point, {required bool tap}) async {
    if (!mounted) return true;
    final viewImages =
        !tap ||
        ref.read(imageViewingGestureProvider) == ImageViewingGesture.tap;
    var before = -_window.controller.offset;
    for (final entry in _window.entries) {
      final layout = entry.layout;
      if (point.dy >= before &&
          point.dy < before + layout.height &&
          layout.cells.isNotEmpty) {
        final i = layout.cellAt(point.dy - before), cell = layout.cells[i];
        // 表格和普通正文共用绘制时的图片矩形，公式也能放大查看。
        final origin = Offset(0, before + layout.starts[i]);
        final local = point - origin;
        for (final visual in cell.positionedInlineImages) {
          if (!visual.rect.contains(local)) continue;
          if (RemotePicture.isResource(visual.image.resourcePath)) {
            if (!mounted) return true;
            return handleRemotePicture(context, ref, widget.bookId, widget.session.book.contentVersion,
                visual.image.resourcePath, viewImages: viewImages);
          }
          if (tap &&
              await _imageNote(
                visual.image.noteLink,
                visual.image.noteText,
                origin + visual.rect.center,
                layout,
                cell.block.id,
                sourceImage: visual.image,
                sourceOffset: cell.offset,
              )) {
            return true;
          }
          if (!mounted) return true;
          if (!viewImages) return false;
          if (tap) await _session.beginManualReading();
          if (!mounted) return true;
          final image = visual.image;
          await showReaderFileImage(
            context,
            image.resourcePath,
            _resources.resolve,
            formula: image.formula != null,
          );
          return true;
        }
        final image = cell
            .positionedImages(_window.options!.contentWidth)
            .where((image) => image.rect.contains(local))
            .lastOrNull;
        final path = image?.block.resourcePath;
        if (image != null && path != null) {
          if (RemotePicture.isResource(path)) {
            if (!mounted) return true;
            return handleRemotePicture(context, ref, widget.bookId, widget.session.book.contentVersion,
                path, viewImages: viewImages);
          }
          if (tap &&
              await _imageNote(
                image.block.noteLink,
                image.block.noteText,
                origin + image.rect.center,
                layout,
                image.block.blockId,
              )) {
            return true;
          }
          if (!mounted) return true;
          if (!viewImages) return false;
          final blockId = image.block.blockId;
          if (tap) await _session.beginManualReading();
          if (!mounted) return true;
          if (await tryReaderImageGallery(
            context,
            ref,
            widget.bookId,
            path,
            chapterId: layout.content.chapterId,
            blockId: blockId,
            isImageVisible: _window.showsImage,
          )) {
            return true;
          }
          if (!mounted) return true;
          await showReaderFileImage(context, path, _resources.resolve);
          return true;
        }
      }
      before += layout.height;
    }
    return false;
  }

  Future<bool> _imageNote(
    String? link,
    String? noteText,
    Offset point,
    ScrollChapter layout,
    String blockId, {
    InlineImagePlacement? sourceImage,
    int sourceOffset = 0,
  }) {
    if (!mounted) return Future.value(true);
    return openReaderImageNote(
      _scrollViewportKey.currentContext!,
      ref: ref,
      bookId: widget.bookId,
      chapters: widget.session.chapters,
      link: link,
      noteText: noteText,
      readingOptions: layout.options ?? _window.options,
      imageChapter: layout.content,
      imageBlockId: blockId,
      sourceImage: sourceImage,
      sourceOffset: sourceOffset,
      point: point,
      theme: widget.settings.theme,
    );
  }

  Future<bool> _linkTap(
    Offset point,
    ScrollSelection? selection,
    ReaderLinkHit? link,
  ) async {
    if (!widget.session.book.format.usesOriginalWebView) return false;
    if (selection == null) return false;
    if (link != null) {
      if (!mounted) return true;
      final box =
          _scrollViewportKey.currentContext!.findRenderObject()! as RenderBox;
      final shown = await openReaderLink(
        context,
        ref: ref,
        bookId: widget.bookId,
        chapters: widget.session.chapters,
        link: link.link!,
        footnote: link.footnote,
        numberedNote: link.numberedNote,
        readingOptions: _window.options,
        anchor: box.localToGlobal(link.anchor),
        theme: widget.settings.theme,
      );
      if (!shown && mounted) {
        ref
            .read(readerProvider.notifier)
            .showNotice(link.footnote ? '没有找到脚注内容' : '书内链接读取失败，请重试');
      }
      return true;
    }
    final locator = selection.hit(point, exact: true);
    if (locator == null) return false;
    final entry = _window.entries.firstWhere(
      (e) => e.layout.content.chapterId == locator.chapterId,
    );
    final cell = entry.layout.cells
        .where(
          (c) =>
              c.block.id == locator.blockId &&
              locator.utf16Offset >= c.offset &&
              locator.utf16Offset <=
                  c.offset +
                      c.measured.text.length -
                      c.measured.displayPrefixLength,
        )
        .firstOrNull;
    // 邻近光标可能吸附到标记边缘，但未命中标记时不能跳到脚注正文。
    if (cell != null &&
        linkAtMeasured(
              cell.measured,
              locator.utf16Offset - cell.offset,
            )?.footnote ==
            true) {
      return false;
    }
    // 本次查询期间保留原文服务，读完关闭订阅；正常阅读不强制打开原书引擎。
    final subscription = ref.listenManual(
      originalLayoutProvider(widget.bookId),
      (_, _) {},
    );
    try {
      final original = await ref.read(
        originalLayoutProvider(widget.bookId).future,
      );
      final chapter = widget.session.chapters[entry.index];
      final map = await original.positionMap(
        entry.index,
        chapter.href!,
        entry.layout.content,
        locator,
      );
      if (!mounted) return true;
      final href = map.linkAt(locator);
      if (href == null) return false;
      final target = original.source.resolveLink(
        original.source.chapterUrl(entry.index),
        href,
      );
      if (target != null) {
        await _session.goToChapterFromToc(
          widget.session.chapters[target.ordinal].id,
          anchorId: target.fragment,
        );
      }
      return true;
    } on Object {
      if (mounted) ref.read(readerProvider.notifier).showNotice('书内链接读取失败，请重试');
      return true;
    } finally {
      subscription.close();
    }
  }
}
