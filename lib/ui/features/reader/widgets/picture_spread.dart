part of '../views/reader_view.dart';

extension _PictureSpread on _ReaderSpreadAreaState {
  // 预览与原图使用不同路径。先解码整幅原图，确认读者仍在这页再替换。
  Future<void> _updatePhoto() async {
    final pair = _pair;
    if (!mounted ||
        pair == null ||
        _moving ||
        _updatingPhoto ||
        !_materials.any((page) => page.originalAvailable)) {
      return;
    }
    final pictures = pair.pictures!;
    final i = pictures.index.byId[pair.left.layout.chapterId]!;
    final spread = widget.settings.settings.spreadEnabled;
    final partner = pair.right == null
        ? i
        : pictures.index.byId[pair.right!.layout.chapterId];
    if (spread
        ? pictures.partner(i) != partner
        : pictures.splits(i) != (pair.shownSide != null)) {
      // 预览宽高有取整误差，恰好跨过横图阈值时，原图需要重新配对或拆页。
      _refreshPhotoPair();
      return;
    }
    _updatingPhoto = true;
    final old = _materials;
    try {
      final pages = await _load(pair);
      if (!mounted ||
          _moving ||
          !identical(old, _materials) ||
          pages.any((p) => p.archiveFrame == null)) {
        for (final p in pages) {
          p.dispose();
        }
        return;
      }
      for (final i in _spreadImages.values) {
        i.dispose();
      }
      _spreadImages.clear();
      _replacePhoto(pages);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final p in old) {
          p.dispose();
        }
      });
    } finally {
      _updatingPhoto = false;
    }
  }

  Future<SpreadPages> _picturePair(
    SpreadPageRef target,
    PictureReading reading,
  ) async {
    final index = reading.index.byId[target.layout.chapterId]!;
    if (!widget.settings.settings.spreadEnabled) {
      return (left: target, right: null);
    }
    // 候选页可能还没有真实尺寸。拿到它后按同一规则复查；若成了单独横图，
    // 另一侧才可能是正确搭档。最多读取左右各一页，不为首次配对读取整本书。
    final adjacent = <int, SpreadPageRef>{};
    var other = reading.partner(index);
    while (other != index && !adjacent.containsKey(other)) {
      final page = await _reader.adjacentSpreadPage(target, other > index);
      if (!mounted ||
          page == null ||
          reading.index.byId[page.layout.chapterId] != other) {
        throw const LayoutCancelled(LayoutCancellationReason.requestSuperseded);
      }
      adjacent[other] = page;
      other = reading.partner(index);
    }
    if (other == index) return (left: target, right: null);
    final nearby = adjacent[other]!;
    return other > index
        ? (left: target, right: nearby)
        : (left: nearby, right: target);
  }

  PictureCrop _crop(_SpreadPair pair) {
    final index = pair.pictures!.index;
    final ordinal = index.byId[pair.left.layout.chapterId]!;
    return PictureCrop(index.pages[ordinal].width, pair.shownSide);
  }

  Future<PreparedPage> _loadPicture(
    _SpreadPair pair,
    SpreadPageRef page,
    int i,
    ImageConfiguration configuration,
    PictureReading pictures,
  ) async {
    final canvas = _canvas(page, i, current: false, spread: pair);
    final side = pair.shownSide;
    if (side != null &&
        _pair?.shownSide != null &&
        identical(_pair?.pictures, pictures) &&
        identical(_pair?.left.layout, page.layout) &&
        _materials.length == 1 &&
        !_materials.first.originalAvailable &&
        _materials.first.archiveFrame != null) {
      return _materials.first.cloneFor(canvas);
    }
    final factor = side == null ? 1.0 : _crop(pair).decodeFactor;
    final loaded = await loadPreparedPicture(
      canvas,
      Size(_size.width * factor / (pair.right == null ? 1 : 2), _size.height) *
          (configuration.devicePixelRatio ?? 1),
      configuration,
      cover: pictures.options.fit == PictureFit.cover,
    );
    if (loaded.archiveFrame == null) {
      pictures.index.failed.add(pictures.index.byId[page.layout.chapterId]!);
    }
    return loaded;
  }

  Rect _pictureSlot(_SpreadPair pair, int count, int index, Size size) {
    final width = size.width / count;
    final x = count == 1 ? 0.0 : pair.side(index) * width;
    return Rect.fromLTWH(x, 0, width, size.height);
  }

  bool _openPicture(Offset point, {required bool hold}) {
    final pair = _pair;
    final pictures = pair?.pictures;
    if (pair == null ||
        pictures == null ||
        !isReady ||
        _moving ||
        _zoomed ||
        ref.read(readerProvider).controlsVisible) {
      return false;
    }
    if (!hold && PictureGalleryOpener.reserveTap(point, _size, paged: true)) {
      return false;
    }
    final fit = pictures.options.fit == PictureFit.cover
        ? BoxFit.cover
        : BoxFit.contain;
    for (final (i, page) in _materials.indexed) {
      final image = page.archiveFrame;
      if (image == null) continue;
      final slot = _pictureSlot(pair, _materials.length, i, _size);
      final source = Size(image.width.toDouble(), image.height.toDouble());
      if (!_crop(pair).fit(source, slot, fit).dst.contains(point)) continue;
      _pictureGallery.open(
        context,
        ref,
        pictures,
        widget.bookId,
        page.page.layout.chapterId,
        (target) =>
            mounted &&
            isReady &&
            _materials.any((m) => m.page.layout.chapterId == target.chapterId),
        shown:
            pictures.index.pendingOriginal.contains(
                  pictures.index.byId[page.page.layout.chapterId],
                ) ||
                page.previewKey != null && page.originalAvailable
            ? (
                image: image,
                resource: page.page.layout.content.blocks.single.resourcePath!,
              )
            : null,
      );
      return true;
    }
    return false;
  }

  // 先读的图片始终是第一个，只有映射到物理位置时才区分左右方向。
  void _paintPictures(
    Canvas canvas,
    Size size,
    _SpreadPair pair,
    List<PreparedPage> pages,
    bool current,
  ) {
    final fit = pair.pictures!.options.fit == PictureFit.cover
        ? BoxFit.cover
        : BoxFit.contain;
    for (final (i, page) in pages.indexed) {
      final rect = _pictureSlot(pair, pages.length, i, size);
      final image = page.archiveFrame;
      if (image == null) {
        final icon = Icons.broken_image_outlined;
        final label = TextPainter(
          text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(
              fontFamily: icon.fontFamily,
              fontSize: 36,
              color: widget.settings.theme.secondary,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(
          canvas,
          rect.center - Offset(label.width / 2, label.height / 2),
        );
        label.dispose();
      } else if (pair.shownSide != null) {
        final bounds = _crop(
          pair,
        ).fit(Size(image.width.toDouble(), image.height.toDouble()), rect, fit);
        canvas.drawImageRect(
          image,
          bounds.src,
          bounds.dst,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        paintImage(
          canvas: canvas,
          rect: rect,
          image: image,
          fit: fit,
          filterQuality: FilterQuality.medium,
        );
      }
    }
    _pictureInfo(pair, current).paint(canvas, size);
  }

  PageInformation _pictureInfo(_SpreadPair pair, bool current) {
    final focus = pair.right ?? pair.left;
    final index = pair.pictures!.index.byId[focus.layout.chapterId]!;
    return readerInformation(
      context,
      ref,
      widget.session,
      widget.settings.settings,
      widget.settings.theme,
      index,
      0,
      bookmarked:
          current &&
          !_pullingBookmark &&
          ref.read(currentBookmarkProvider(widget.bookId)) != null,
      imageSide: pair.shownSide,
      simplifiedPage: true,
      showReturnProgress: false,
    );
  }

  Widget _pictureDetail(
    _SpreadPair pair,
    List<PreparedPage> pages,
    double scale,
  ) {
    final fit = pair.pictures!.options.fit == PictureFit.cover;
    final pixels =
        Size(_size.width / pages.length, _size.height) *
        (scale * MediaQuery.devicePixelRatioOf(context));
    if (pair.shownSide != null) {
      final material = pages.single;
      final crop = _crop(pair);
      final frame = material.archiveFrame!;
      final size = Size(frame.width.toDouble(), frame.height.toDouble());
      final bounds = crop.fit(
        size,
        Offset.zero & _size,
        fit ? BoxFit.cover : BoxFit.contain,
      );
      final scale = bounds.dst.width / bounds.src.width;
      // 高清帧沿用静态帧的几何，避免缩放时露出另一侧或在交接时跳动。
      return Stack(
        children: [
          Positioned.fromRect(
            rect: bounds.dst,
            child: ClipRect(
              child: Stack(
                children: [
                  Positioned(
                    left: -bounds.src.left * scale,
                    top: -bounds.src.top * scale,
                    width: size.width * scale,
                    height: size.height * scale,
                    child: Image(
                      image: PictureRaster(
                        material.page.resolveResource(
                          material
                              .page
                              .layout
                              .content
                              .blocks
                              .single
                              .resourcePath!,
                        ),
                        Size(pixels.width * crop.decodeFactor, pixels.height),
                        cover: fit,
                      ),
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return Row(
      textDirection: pair.rightFirst ? TextDirection.rtl : TextDirection.ltr,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final material in pages)
          Expanded(
            child: Image(
              image: PictureRaster(
                material.page.resolveResource(
                  material.page.layout.content.blocks.single.resourcePath!,
                ),
                pixels,
                cover: fit,
              ),
              fit: fit ? BoxFit.cover : BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
      ],
    );
  }
}
