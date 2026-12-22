part of 'vertical_paginator.dart';

extension _VerticalIllustrations on VerticalPaginator {
  // 只用这个半页实际可用的净宽。即使公式是本段第一列，前一段仍可能占了半页。
  ({double width, double textOffset})? _fitMediaWidth(
    List<VerticalUnit> units,
    int from,
    int end,
    double width,
    double top,
    double bottom,
  ) {
    var before = 0.0, after = 0.0;
    for (var i = from; i < end; i++) {
      final ink = units[i].ink;
      if (ink is _InlineBoxInk) {
        if (ink.width > _available && _start != null) return null;
        final spare = (ink.width - width) / 2;
        before = math.max(before, spare);
        after = math.max(after, spare);
      }
      if (ink is! VerticalMediaInk) continue;
      final figure = ink.figure;
      final normal = figure.size;
      if (normal.isEmpty) continue;
      final ratio = compactImageScale(
        _available / normal.width,
        (bottom - top) / normal.height,
      );
      if (ratio == null ||
          (ratio < 1 && !canCompactIllustration(figure.block, composer.tree))) {
        if (_start != null || _exclusions.isNotEmpty) return null;
      }
      // 同列多幅图可能向相反方向偏移。分别留出文字两侧所需空间，
      // 避免把基线偏移当边距、再乘一次对齐比例。
      final fitted = math.min(_available, normal.width * (ratio ?? 1));
      final delta = fitted - width;
      final offset = _mediaOffset(figure, delta);
      before = math.max(before, offset);
      after = math.max(after, delta - offset);
    }
    final requested = width + before + after;
    if (requested > _available + .001 &&
        _start != null &&
        requested <= viewport.width &&
        before + after > 0) {
      return null;
    }
    final column = math.max(width, math.min(requested, _available));
    if (column > width &&
        _exclusions.any(
          (r) =>
              r.left < _right &&
              r.right > _right - column &&
              r.top < bottom &&
              r.bottom > top,
        )) {
      return null;
    }
    return (width: column, textOffset: math.min(before, column - width));
  }

  double _mediaOffset(VerticalFigure figure, double difference) =>
      difference * _mediaFraction(figure.align) + figure.lift;

  double _mediaFraction(String? align) => switch (align) {
    'top' || 'text-top' => 0.0,
    'bottom' || 'text-bottom' => 1.0,
    'baseline' => .82,
    _ => .5,
  };

  VerticalPiece _alignMedia(
    VerticalPiece piece,
    double width,
    double column,
    double textOffset,
  ) {
    final ink = piece.ink;
    if (column == width && ink is! VerticalMediaInk) return piece;
    var box = Size(width, piece.rect.height);
    if (ink is VerticalMediaInk) {
      final size = ink.figure.size;
      if (!size.isEmpty) {
        box =
            size *
            math.min(
              1.0,
              math.min(column / size.width, piece.rect.height / size.height),
            );
      }
    }
    final offset = ink is VerticalMediaInk
        ? (textOffset - _mediaOffset(ink.figure, box.width - width)).clamp(
            0.0,
            math.max(0.0, column - box.width),
          )
        : textOffset;
    return (
      blockId: piece.blockId,
      start: piece.start,
      end: piece.end,
      rect: Rect.fromCenter(
        center: Offset(_right - box.width / 2 - offset, piece.rect.center.dy),
        width: box.width,
        height: box.height,
      ),
      gapBefore: piece.gapBefore,
      ink: piece.ink,
    );
  }

  VerticalFigure _fitFigure(
    VerticalFigure image,
    double reserve,
    double heightReserve,
  ) {
    if (_exclusions.isNotEmpty) _nextBand();
    final size = image.size;
    if (size.isEmpty) return image;
    final ratio = compactImageScale(
      (_available - reserve) / size.width,
      (_bandRect.height - heightReserve) / size.height,
    );
    if (ratio != null && ratio >= 1 - 1e-9) return image;
    if (_start != null &&
        (ratio == null ||
            !canCompactIllustration(image.block, composer.tree))) {
      _nextBand();
    } else if (_start != null) {
      return image.resized(size * ratio!);
    }
    // 空白页只做一次正常适配，绝不基于前一页已缩小的结果再缩。
    final scale = math.min(
      1.0,
      math.min(
        math.max(1.0, _available - reserve) / size.width,
        math.max(1.0, _bandRect.height - heightReserve) / size.height,
      ),
    );
    return image.resized(size * scale);
  }

  // 有独立坐标的图注留给下一步绝对定位，不预留跟图空间，也不重复绘制。
  bool _independentCaption(int index) {
    final styles = composer.styles;
    if (styles == null) return false;
    for (final element
        in composer.tree.source?.chainOfBlock(index) ??
            const <DisplayElement>[]) {
      if (element.firstBlock != index) continue;
      final style = styles[element.styleId ?? 0].block;
      if (style.position == PositionSpec.absolute && style.inset != null) {
        return true;
      }
    }
    return false;
  }

  ContentBlock? _figureCaption(
    ContentBlock block,
    int nextIndex,
    VerticalFigure figure,
  ) {
    final caption = composer.content.blocks.elementAtOrNull(nextIndex);
    final withCaption =
        figure.block.imageFit?.quarterTurn != true &&
        caption != null &&
        (caption.kind == BlockKind.caption ||
            composer.tree.galleryCaptions[block.id]?.id == caption.id) &&
        !composer.tree.hiddenBlocks.contains(nextIndex) &&
        composer.tree.pageBreaks[caption.id]?.contains(0) != true &&
        !_localHorizontal(nextIndex) &&
        !_independentCaption(nextIndex);
    return withCaption ? caption : null;
  }

  // 标题预排与正式落图必须为同一段图注预留相同的宽度。
  ({bool whole, double width}) _captionReserve(
    List<VerticalColumnFit> lines,
    int length,
    double pitch,
    double imageWidth,
    double gap,
    double width,
  ) {
    final whole =
        lines.isNotEmpty &&
        lines.last.next == length &&
        lines.length * pitch + imageWidth + gap <= width + .001;
    return (
      whole: whole,
      width: lines.isEmpty
          ? 0.0
          : whole
          ? lines.length * pitch
          : math.min(pitch, width * .45),
    );
  }

  Future<
    (
      List<VerticalUnit>,
      double,
      double,
      List<VerticalColumnFit> Function(double),
      _CaptionBox?,
    )
  >
  _captionLayout(
    int nextIndex,
    ContentBlock? caption,
    double size,
    double maxWidth, {
    double? captionExtent,
  }) async {
    final label = caption != null
        ? await _withImages(nextIndex, size, wrap: true)
        : const <VerticalUnit>[];
    final texts = [for (final u in label) u.text];
    final frame = caption == null
        ? null
        : _CaptionBox(
            composer,
            nextIndex,
            size,
            captionExtent ?? _bandRect.height,
            authoredVertical,
          );
    final labelSize = caption != null && caption.runs.isNotEmpty
        ? composer.options.textScaler.scale(
            composer.measurer
                    .runForLayout(caption, caption.runs.first)
                    .style
                    .fontSize ??
                size,
          )
        : size;
    final pitch =
        math.max(labelSize, label.fold(0.0, (n, u) => math.max(n, u.ink.em))) *
        1.2;
    // 一起试排图与说明，保留图名的字号。图变窄后说明可能多占一列。
    List<VerticalColumnFit> columns(double extent) {
      extent = frame?.room(extent) ?? extent;
      final result = <VerticalColumnFit>[];
      for (
        var from = 0;
        from < label.length && result.length * pitch < maxWidth;
      ) {
        final fit = fitVerticalColumn(
          label,
          texts,
          from,
          extent,
          justify: false,
        );
        if (fit.next <= from) break;
        result.add(fit);
        from = fit.next;
      }
      return result;
    }

    return (label, labelSize, pitch, columns, frame);
  }

  bool _independentImage(ContentBlock block, double parentWidth) {
    if (!_imageChapter) return false;
    if (composer.content.isFixedImagePage ||
        composer.tree.fullPageImageId == block.id) {
      return true;
    }
    final style = composer.styles?[block.styleId ?? 0];
    if (oversizedImagePage(style, viewport)) return true;
    // 只有图片的章节也可能是多幅定宽小图。保留明确的小尺寸和父框限宽。
    if (parentWidth < viewport.width - .01) return false;
    final size = style?.size;
    if (size == null || !size.hasDimensions) return true;
    final normal = composer.measurer.measure(block).imageSize;
    return normal != null &&
        (normal.width >= viewport.width - .01 ||
            normal.height >= viewport.height - .01);
  }

  Future<void> _placeImage(int index, ContentBlock block, double size) async {
    final tree = composer.tree;
    if (_bandCount == 1 &&
        (tree.fullPageImageId == block.id ||
            tree.openingArtworkEdges.containsKey(block.id))) {
      final art = composer.measurer.measure(block);
      if (art.paperArtwork) {
        final rect = PageFragment.whole(art, y: 0).imageRectIn(viewport.width)!;
        // 与横排共用纸面坐标，保留左、上负坐标，绘制和点击均使用同一矩形。
        _addImage(art, rect);
        _start ??= PageAnchor(
          blockId: block.id,
          utf16Offset: 0,
          affinity: LocatorAffinity.before,
        );
        _end = PageAnchor(
          blockId: block.id,
          utf16Offset: 0,
          affinity: LocatorAffinity.after,
        );
        _right = math.max(0, rect.left);
        return;
      }
    }
    final parentWidth = composer.measurer.imageContainerWidth(block);
    final standalone = _independentImage(block, parentWidth);
    var figure = verticalFigure(
      block: block,
      sourceIndex: index,
      tree: composer.tree,
      styles: composer.styles,
      viewport: _mediaSize,
      fontSize: size,
      authoredVertical: authoredVertical,
      standalone: standalone,
      allowDecoration:
          composer.content.blocks.elementAtOrNull(index + 1)?.kind !=
          BlockKind.caption,
      repeated: (_imageCounts[block.resourcePath] ?? 0) > 1,
      parentInlineExtent: _rawBand.height,
      containerWidth: parentWidth,
    );
    if (figure.size.isEmpty) return;
    final nextIndex = index + 1;
    final caption = _figureCaption(block, nextIndex, figure);
    final withCaption = caption != null;
    final wrap =
        figure.side == VerticalImageSide.top ||
        figure.side == VerticalImageSide.bottom;
    final leader = composer.tree.galleryFirst[block.id];
    final gallery =
        leader != null &&
            !standalone &&
            !wrap &&
            !withCaption &&
            figure.block.imageFit?.quarterTurn != true &&
            canCompactIllustration(figure.block, composer.tree)
        ? leader
        : null;
    final original = figure.size;
    final shared = gallery == null || gallery == block.id
        ? null
        : _gallerySizing.target(gallery, original);
    final edges = standalone ? EdgeInsets.zero : figure.insets;
    final gap = size * .32;
    // 连图按第一张统一缩放。页尾装饰可以使用原本预留的图间空白。
    final occupied = gallery == null
        ? gap + edges.horizontal
        : math.max(gap, edges.horizontal);
    final (label, labelSize, pitch, columns, frame) = await _captionLayout(
      nextIndex,
      caption,
      size,
      _mediaSize.width,
      captionExtent: wrap ? math.min(_bandRect.height, parentWidth) : null,
    );
    // 独立图旁空出的上下区域也可排字。浮图旁的空白属于绕排正文。
    final frameWidth = frame?.edges.horizontal ?? 0.0;
    // 图注可以宽于图片。按父容器限制整组，并将较长的一边留给绕排。
    double captionHeight(double imageHeight) {
      if (!wrap) return _bandRect.height;
      final wanted = frame?.length.use(0) ?? 0;
      final room = math.min(_bandRect.height, parentWidth);
      return math.max(
        imageHeight,
        math.min(room, wanted + (frame?.edges.vertical ?? 0)),
      );
    }

    if (composer.tree.portraits[block.id] != null && _portraitReserve > 0) {
      final room = _available - occupied - _portraitReserve;
      _portraitReserve = 0;
      final ratio = compactImageScale(room / figure.size.width, 1);
      if (ratio != null) {
        figure = VerticalFigure(figure.block, figure.side, figure.size * ratio);
      } else {
        figure = _fitFigure(figure, occupied, 0);
      }
    } else if (standalone) {
      _flush();
      _right = _flow!.begin(viewport.width);
    } else if (shared != null) {
      // 后图不按页尾余宽再次缩小。容不下首图的尺寸就整张换列或换页。
      if (_exclusions.isNotEmpty ||
          _start != null && _available + .001 < shared.width + occupied) {
        _nextBand();
      }
      figure = VerticalFigure(figure.block, figure.side, shared);
    } else {
      if (_exclusions.isNotEmpty) _nextBand();
      final normal = figure;
      final natural = columns(captionHeight(figure.size.height));
      // 空白页能完整放下的图名，必须跟图同页。只有空白页也排不完的
      // 长说明才允许分列续排。每次多出一列都从原图尺寸重算，防止累乘。
      final plan = _captionReserve(
        natural,
        label.length,
        pitch,
        normal.size.width,
        occupied +
            frameWidth +
            (frame?.extraSpace(natural.length * pitch) ?? 0),
        _mediaSize.width,
      );
      var reserve =
          plan.width + frameWidth + (frame?.extraSpace(plan.width) ?? 0);
      while (true) {
        figure = _fitFigure(normal, occupied + reserve, 0);
        if (!plan.whole || figure.size == normal.size) break;
        final actual = columns(captionHeight(figure.size.height));
        final required =
            actual.length * pitch +
            frameWidth +
            (frame?.extraSpace(actual.length * pitch) ?? 0);
        if (actual.last.next == label.length && required <= reserve + .001) {
          break;
        }
        if (required <= reserve + .001 ||
            required + occupied >= _mediaSize.width) {
          _nextBand();
          figure = normal;
          break;
        }
        reserve = required;
      }
    }
    if (gallery == block.id) {
      _gallerySizing.start(block.id, original, figure.size);
    }
    // 续页只有大图时，首图为标题让出的宽度均分到两边。外框和点击也跟图走。
    if (shared != null && _start == null && shared.width > viewport.width / 2) {
      final center = math.min(
        _right,
        (viewport.width + shared.width) / 2 + edges.right,
      );
      _flow!.right -= _right - center;
      _right = center;
    }
    final band = _bandRect;
    final x = standalone
        ? (viewport.width - figure.size.width) / 2
        : _right - edges.right - figure.size.width;
    final align = standalone || authoredVertical
        ? null
        : composer.measurer.imageAlignment(block);
    final free = math.max(
      0.0,
      band.height - edges.vertical - figure.size.height,
    );
    final y =
        band.top +
        edges.top +
        switch (figure.side) {
          VerticalImageSide.top => 0.0,
          VerticalImageSide.bottom => free,
          _ when align == 'left' || align == 'start' => 0.0,
          _ when align == 'right' || align == 'end' => free,
          _ => free / 2,
        };
    final rect = Offset(x, y) & figure.size;
    _addImage(figure.block, rect);
    _start ??= PageAnchor(
      blockId: block.id,
      utf16Offset: 0,
      affinity: LocatorAffinity.before,
    );
    _end = PageAnchor(
      blockId: block.id,
      utf16Offset: 0,
      affinity: LocatorAffinity.after,
    );
    var groupLeft = rect.left - edges.left;
    var outside = rect;
    if (withCaption && label.isNotEmpty && frame != null) {
      var next = 0;
      final along = captionHeight(rect.height);
      final origin = figure.side == VerticalImageSide.bottom
          ? rect.bottom - along
          : rect.top;
      final limit = wrap
          ? Rect.fromLTWH(
              rect.left,
              origin.clamp(band.top, math.max(band.top, band.bottom - along)),
              rect.width,
              math.min(along, band.height),
            )
          : band;
      if (wrap) outside = rect.expandToInclude(limit);
      final room = frame.room(limit.height);
      final edge = frame.edges;
      final start = groupLeft;
      final frameTop = limit.top + frame.offset(limit.height);
      final top = frameTop + edge.top;
      groupLeft -= edge.right;
      for (final fit in columns(limit.height)) {
        if (groupLeft - pitch - edge.left < (_flow?.trailing ?? 0) - .001) {
          break;
        }
        if (next == 0) {
          _fragments.add(PageFragment.whole(blocks[nextIndex], y: y));
        }
        final extent = label
            .getRange(fit.start, fit.visibleEnd)
            .fold(0.0, (s, u) => s + u.advance);
        final left = groupLeft - pitch;
        final area = Rect.fromLTRB(
          left,
          top + math.max(0.0, (room - extent) * frame.fraction),
          left + labelSize,
          top + room,
        );
        for (final piece in verticalColumnPieces(
          caption.id,
          label,
          area,
          fit: fit,
        )) {
          _appendPiece(piece);
        }
        next = fit.next;
        groupLeft = left;
      }
      if (next > 0) {
        groupLeft -= edge.left;
        if (next == label.length) {
          groupLeft = math.max(
            _flow?.trailing ?? 0.0,
            math.min(groupLeft, start - frame.minimum - edge.horizontal),
          );
        }
        frame.paint(
          _locals,
          Rect.fromLTRB(
            groupLeft,
            frameTop,
            start,
            frameTop + room + edge.vertical,
          ),
          continued: next < label.length,
        );
      } else {
        groupLeft = start;
      }
      if (next == label.length) {
        _takenCaptions.add(nextIndex);
        final flow = _flow!;
        if (composer.tree.chains[index].any((c) => !c.last)) {
          // 图片已经排入，沿用实际起点。共用外框按图注的末端结算。
          _flow =
              VerticalFlow(
                  composer,
                  index,
                  _rawBand.size,
                  rotate: !authoredVertical,
                  local: false,
                  captionEnd: nextIndex,
                )
                ..right = flow.right
                ..continued = flow.continued
                ..placed = true;
        }
      } else if (next > 0) {
        _captionStarts[nextIndex] = next;
      }
    }
    if (standalone) {
      _finishBlock(standalone: true);
    } else if (wrap && !_captionStarts.containsKey(nextIndex)) {
      _exclusions.add(
        Rect.fromLTRB(
          groupLeft - gap,
          figure.side == VerticalImageSide.top
              ? band.top
              : outside.top - gap - edges.top,
          rect.right,
          figure.side == VerticalImageSide.bottom
              ? band.bottom
              : outside.bottom + gap,
        ),
      );
    } else {
      _right = groupLeft - gap;
    }
  }

  void _addImage(MeasuredBlock block, Rect rect) {
    _flow?.placed = true;
    _fragments.add(
      PageFragment(
        block: block,
        lineFrom: 0,
        lineTo: 0,
        y: rect.top,
        height: rect.height,
        imagePlacement: rect,
      ),
    );
  }
}
