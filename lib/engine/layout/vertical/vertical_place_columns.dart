part of 'vertical_paginator.dart';

extension _VerticalColumnPlacement on VerticalPaginator {
  double _columnPitch(
    int index,
    double extra,
    double size,
    double? lineHeight,
    double width,
  ) => math.max(
    composer.tree.frameLabels.contains(index)
        ? width
        : lineHeight ?? size * composer.options.settings.lineHeight,
    width + 2 * extra,
  );

  // 宽度和注音只影响本列。标题与表题预留空间也使用同一份断列结果。
  ({double step, double extra, double width}) _columnMetrics(
    int index,
    List<VerticalUnit> units,
    VerticalColumnFit fit,
    double size,
    double? lineHeight,
  ) {
    var width = size, extra = 0.0;
    for (var i = fit.start; i < fit.visibleEnd; i++) {
      final ink = units[i].ink;
      width = math.max(width, ink.em);
      extra = math.max(extra, ink.sideSpace);
    }
    width = math.min(width, _mediaSize.width);
    extra *= size;
    return (
      step: _columnPitch(index, extra, size, lineHeight, width),
      extra: extra,
      width: width,
    );
  }

  Iterable<int> _placeColumns(
    int index,
    ContentBlock block,
    List<VerticalUnit> units,
    List<String> strings,
    double size, {
    int? sectionStyle,
  }) sync* {
    var sealed = firstPage + pages.length;
    final blanks = composer.tree.blankLines.containsKey(index)
        ? composer.measurer.blankLineExtents(block, index)
        : null;
    final settings = composer.options.settings;
    final legend = composer.tree.legends[index];
    final justify = legend == null && _justifies(index);
    final dropped = _dropInitial(index, units, size);
    final styleId =
        sectionStyle ?? composer.tree.authorStyleIdFor(index) ?? block.styleId;
    final author = composer.styles?[styleId ?? 0];
    final bodySpacing = _flow?.bodySpacing == true;
    final lineHeight = bodySpacing
        ? null
        : author?.text.lineHeight?.resolvePx(
            fontSize: size,
            rootFontSize: composer.fontSize,
          );
    final normalStep = _columnPitch(index, 0, size, lineHeight, size);
    final legendStyle = legend == null
        ? null
        : composer.styles?[legend.element.styleId ?? 0];
    final margin = legendStyle?.block.margin;
    final align = margin?.left?.isAuto == true
        ? (margin?.right?.isAuto == true ? 'center' : 'end')
        : resolveBookAlignment(
            author?.block.textAlign?.name,
            author?.table.direction == 'rtl',
          );
    final indent = author?.block.textIndent;
    if (sectionStyle == null || units.firstOrNull?.start == 0) {
      _right -= (composer.tree.leadingBreaks[index] ?? 0) * normalStep;
    }
    if (sectionStyle == null &&
        block.kind == BlockKind.heading &&
        _start != null) {
      var headingWidth = size * settings.paragraphGapEm;
      for (
        var offset = 0;
        offset < units.length && headingWidth <= viewport.width;
      ) {
        final fit = fitVerticalColumn(
          units,
          strings,
          offset,
          _bandHeight,
          justify: false,
        );
        offset = fit.next;
        headingWidth += _columnMetrics(
          index,
          units,
          fit,
          size,
          lineHeight,
        ).step;
      }
      final nextIsTable = _tableOffsets.containsKey(index + 1);
      if (_right <
          math.min(viewport.width, headingWidth) +
              (nextIsTable
                  ? size * 4
                  : composer.fontSize * settings.lineHeight)) {
        _nextBand();
      }
    }
    var initial = _captionStarts.remove(index) ?? dropped;
    if (_startOffset > 0) {
      initial = units.indexWhere((u) => u.start == _startOffset);
      _startOffset = 0;
      if (initial < 0) throw const InvalidVerticalRestart();
    }
    var reserve = size;
    for (var from = initial; from < units.length;) {
      final clears = composer.tree.clearBreaks[index];
      if (clears != null && from > 0 && strings[from - 1] == '\n') {
        _clearFloats(
          clears[units[from - 1].start] ?? clears[units[from - 1].end],
        );
      }
      if (units[from].ink case final VerticalMediaInk ink
          when strings[from] == '\n') {
        var figure = ink.figure;
        final gap = size * .32;
        figure = _fitFigure(figure, gap, 0);
        final band = _bandRect;
        final top = figure.side == VerticalImageSide.top;
        final image =
            Offset(
              _right - figure.size.width,
              top ? band.top : band.bottom - figure.size.height,
            ) &
            figure.size;
        _addImage(figure.block, figure.contentIn(image));
        _start ??= PageAnchor(
          blockId: block.id,
          utf16Offset: units[from].start,
        );
        _end = PageAnchor(blockId: block.id, utf16Offset: units[from].end);
        _exclusions.add(
          Rect.fromLTRB(
            image.left - gap,
            top ? band.top : image.top - gap,
            image.right,
            top ? image.bottom + gap : band.bottom,
          ),
        );
        from++;
        continue;
      }
      final band = _bandRect;
      final probeLeft = math.max(0.0, _right - reserve);
      reserve = size;
      var top = band.top, bottom = band.bottom;
      for (final exclusion in _exclusions) {
        if (exclusion.left >= _right || exclusion.right <= probeLeft) continue;
        if (exclusion.top <= band.top) {
          top = math.max(top, exclusion.bottom);
        } else {
          bottom = math.min(bottom, exclusion.top);
        }
      }
      if (bottom - top < math.min(size, band.height) &&
          _exclusions.isNotEmpty) {
        _right -= normalStep;
        continue;
      }
      final bandStart = top;
      final marker =
          from == 0 &&
              block.kind == BlockKind.listItem &&
              bottom - top >= size * 2
          ? composer.measurer.markerForLayout(block)
          : null;
      final inset = marker == null
          ? 0.0
          : math.min(bottom - top - size, composer.markerExtent(index, size));
      top += inset;
      if (block.kind == BlockKind.codeBlock) {
        top += verticalCodeInset(units, from, bottom - top);
      }
      if (from == 0 &&
          (sectionStyle == null || units[from].start == 0) &&
          _flow?.intrinsicLabel != true &&
          composer.measurer.allowsIndent(
            block,
            index,
            0,
            composer.options.readerIndents(block.kind),
            indent,
            align == 'end' ? 'right' : align,
          )) {
        // 开关只决定是否补入阅读器缩进，不能清掉原书明确写的 2em。
        final requested = indent != null && !indent.isAuto
            ? indent.resolve(
                LengthContext(
                  fontSize: size,
                  rootFontSize: composer.fontSize,
                  reference: bottom - top,
                ),
              )
            : composer.options.readerIndents(block.kind)
            ? 2 * size
            : 0.0;
        top += verticalFirstIndent(
          requested,
          top,
          bottom,
          size,
          inset: top > band.top,
        );
      }
      final fitted = fitVerticalColumn(
        units,
        strings,
        from,
        // 字体返回的字形步进和 TextPainter 的合计会有亚像素舍入差。
        // 只有按文字收缩的标签允许在一个物理像素以内消化这个误差。
        bottom - top + (_flow?.intrinsicLabel == true ? .25 : 0),
        justify: justify,
        softBreaks: composer.tree.softBreaks[index],
        hyphenate:
            block.kind != BlockKind.codeBlock && author?.text.hyphens != 'none',
      );
      final (:step, :width, :extra) = _columnMetrics(
        index,
        units,
        fitted,
        size,
        lineHeight,
      );
      final left = math.max(0.0, _right - extra - width);
      // 碰到新的浮动区域时才重新断列。每次重试至少多避开一个区域。
      if (left < probeLeft &&
          _exclusions.any(
            (r) => r.left < _right && r.right > left && r.right <= probeLeft,
          )) {
        reserve = extra + width;
        continue;
      }
      if (_available + .001 < step &&
          _start != null &&
          (_flow?.placed == true ||
              (_flow?.right ?? viewport.width) < viewport.width)) {
        final options = composer.options;
        if (from > 0 &&
            bodySpacing &&
            _bandCount == 1 &&
            !_hadBands &&
            (options.spreadViewport || settings.spreadEnabled) &&
            settings.pageMargins.right == 0 &&
            _frames.isEmpty &&
            _flow!.layers.isEmpty &&
            _locals.isEmpty &&
            _cells.isEmpty &&
            _repeated.isEmpty &&
            _fragments.every((f) => f.imagePlacement == null)) {
          distributeVerticalRemainder(_pieces, _right - _flow!.trailing);
        }
        _nextBand();
        continue;
      }
      if (_start == null &&
          _bandCount == 1 &&
          _right == viewport.width &&
          _flow?.layers.isEmpty == true &&
          bodySpacing &&
          sectionStyle == null &&
          _rules.isEmpty &&
          _locals.isEmpty &&
          _backgrounds.isEmpty &&
          _exclusions.isEmpty &&
          _positionOrigins.isEmpty &&
          dropped == 0 &&
          _takenCaptions.isEmpty &&
          !composer.tree.flows.containsKey(index) &&
          block.inlineImages.isEmpty &&
          block.inlineBoxes.isEmpty &&
          !composer.tree.inlineLayoutCandidates.containsKey(index) &&
          !composer.tree.leadingBreaks.containsKey(index) &&
          !composer.formulas.containsKey(index) &&
          (from == 0 ||
              units[from - 1].end == units[from].start &&
                  !_latinBoundary.hasMatch(units[from].text))) {
        restart?.record(firstPage + pages.length, index, units[from].start);
      }
      if (!justify &&
          (align == 'center' || align == 'right' || align == 'end')) {
        final used = units
            .getRange(from, fitted.visibleEnd)
            .fold(0.0, (v, u) => v + u.advance);
        top +=
            math.max(0.0, bottom - top - used) *
            (align == 'center' ? 0.5 : 1.0);
      }
      final media = _fitMediaWidth(units, from, fitted.end, width, top, bottom);
      if (media == null) {
        _nextBand();
        continue;
      }
      final actualWidth = media.width;
      if (marker != null) {
        _repeated.add((
          blockId: block.id,
          start: 0,
          end: 0,
          gapBefore: 0.0,
          ink: VerticalTextInk(
            marker,
            composer.style(size * .85),
            sideways: marker.length > 1,
          ),
          rect: Rect.fromLTWH(left, bandStart, width, inset),
        ));
      }
      if (_fragments.lastOrNull?.block != blocks[index]) {
        _fragments.add(PageFragment.whole(blocks[index], y: top));
      }
      for (final piece in verticalColumnPieces(
        block.id,
        units,
        Rect.fromLTRB(left, top, left + width, bottom),
        fit: fitted,
      )) {
        if (legend != null && from == 0) {
          final key = (_band, legend.parent!.element.id);
          _legendBounds[key] =
              _legendBounds[key]?.expandToInclude(piece.rect) ?? piece.rect;
        }
        _appendPiece(_alignMedia(piece, width, actualWidth, media.textOffset));
      }
      final hasFloat =
          fitted.end < units.length &&
          strings[fitted.end] == '\n' &&
          units[fitted.end].ink is VerticalMediaInk;
      from = hasFloat ? fitted.end : fitted.next;
      _right -= step + actualWidth - width;
      if (!hasFloat && blanks != null && fitted.next > fitted.end) {
        final skipped = blanks[units[fitted.end].start];
        if (skipped != null) {
          for (final extent in skipped) {
            _right -= extent;
          }
        }
      }
      if (firstPage + pages.length > sealed) {
        sealed = firstPage + pages.length;
        yield sealed;
      }
    }
    if (block.kind == BlockKind.listItem &&
        composer.tree.sameCompactList(index, index + 1)) {
      return;
    }
    if (bodySpacing) {
      _right -=
          composer.options.gapBefore(
            block.kind,
            composer.content.blocks.elementAtOrNull(index + 1)?.kind ??
                BlockKind.paragraph,
          ) ??
          settings.paragraphGap;
    } else if (sectionStyle == null &&
        author?.block.margin == null &&
        !composer.tree.frameLabels.contains(index)) {
      _right -= size * settings.paragraphGapEm;
    }
  }
}
