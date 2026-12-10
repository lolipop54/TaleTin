part of 'simplified_scroll_area.dart';

mixin _SimplifiedScrollTap on ConsumerState<SimplifiedScrollArea> {
  // 点击坐标以正文视口为原点。气泡需要从同一个视口换算到屏幕坐标。
  final _scrollViewportKey = GlobalKey();
  ScrollWindow get _window;
  ScrollResources get _resources;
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
    if (!mounted) return true;
    // 和分页一样，只有命中已排出的链接才读取目标。普通正文继续交给控制栏。
    if (hit == null) return false;
    final box =
        _scrollViewportKey.currentContext!.findRenderObject()! as RenderBox;
    final shown = await openReaderLink(
      context,
      ref: ref,
      bookId: widget.bookId,
      chapters: widget.session.chapters,
      link: hit.link!,
      footnote: hit.footnote,
      numberedNote: hit.numberedNote,
      readingOptions: _window.options,
      anchor: box.localToGlobal(hit.anchor),
      theme: widget.settings.theme,
    );
    if (!shown && mounted) {
      ref
          .read(readerProvider.notifier)
          .showNotice(hit.footnote ? '没有找到脚注内容' : '书内链接读取失败，请重试');
    }
    return true;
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
          await showReaderBookImage(
            context,
            ref,
            path,
            bookId: widget.bookId,
            chapterId: layout.content.chapterId,
            blockId: image.block.blockId,
            resolveResource: _resources.resolve,
            isImageVisible: _window.showsImage,
          );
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
}
