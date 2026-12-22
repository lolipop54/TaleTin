part of 'vertical_paginator.dart';

extension _VerticalPictureGroups on VerticalPaginator {
  // 与横排共用姓名、肖像、介绍的识别。段落本身依旧走普通排版，
  // 这里只提前计算所需的列数，避免把姓名孤零零留在上一页。
  Future<void> _reservePortrait(int index) async {
    final tree = composer.tree;
    final list = composer.content.blocks;
    if (_bandCount != 1 ||
        _localHorizontal(index) ||
        [
          index + 1,
          index + 2,
        ].any((i) => tree.pageBreaks[list[i].id]?.contains(0) == true)) {
      return;
    }
    final prefs = composer.options.settings;
    VerticalFlow flow(int i) => VerticalFlow(
      composer,
      i,
      _rawBand.size,
      rotate: !authoredVertical,
      local: false,
    );
    Future<({double whole, double start})> span(int i) async {
      final item = list[i], f = flow(i), em = composer.sizeOf(item);
      final units = await _withImages(i, em, wrap: true);
      final text = [for (final u in units) u.text];
      final extent = f.content(_rawBand).height;
      final pitch = math.max(
        em * prefs.lineHeight,
        units.fold(
          em,
          (w, u) => math.max(w, u.ink.em + 2 * em * u.ink.sideSpace),
        ),
      );
      var count = 0;
      for (
        var from = 0;
        from < units.length && count * pitch < viewport.width;
      ) {
        final fit = fitVerticalColumn(
          units,
          text,
          from,
          math.max(em, extent - (from == 0 ? 2 * em : 0)),
          justify: _justifies(i),
        );
        if (fit.next <= from) break;
        count++;
        from = fit.next;
      }
      final pad = f.leading + f.trailing;
      return (
        whole: count * pitch + pad,
        start: math.min(2, count) * pitch + pad,
      );
    }

    final header = await span(index), bio = await span(index + 2);
    final image = list[index + 1], em = composer.sizeOf(image);
    final f = flow(index + 1);
    final base = verticalFigure(
      block: image,
      sourceIndex: index + 1,
      tree: tree,
      styles: composer.styles,
      viewport: Size(
        math.max(1, viewport.width - f.leading - f.trailing),
        f.content(_rawBand).height,
      ),
      fontSize: em,
      authoredVertical: authoredVertical,
      standalone: false,
      containerWidth: composer.measurer.imageContainerWidth(list[index + 1]),
    );
    final fixed =
        header.whole + prefs.paragraphGap + f.leading + f.trailing + em * .32;
    // 先按正常尺寸预留全段。余宽不足时使用同一套 40% 限制，
    // 宁可让长介绍续排，也不把肖像压缩成一条细线。
    final minimum = base.size.width * minimumCompactImageScale;
    final room = viewport.width - fixed;
    final keep = room + .001 >= minimum + bio.whole
        ? bio.whole
        : math.max(0.0, math.min(bio.start, room - minimum));
    if (_start != null &&
        (_right + .001 < fixed + minimum + keep || _exclusions.isNotEmpty)) {
      _nextBand();
    }
    _portraitReserve = keep;
  }

  // 两张连续图片通过负边距叠放时，共用横排的百分比参照宽度。
  // 只移动合成后的图组，内部图片和投影方向都不变。
  bool _placeOverlay(int index, double em) {
    final list = composer.content.blocks;
    final second = list.elementAtOrNull(index + 1);
    final sheet = composer.styles;
    if (authoredVertical ||
        second == null ||
        second.kind != BlockKind.image ||
        second.resourcePath == null ||
        sheet == null ||
        composer.tree.hiddenBlocks.contains(index + 1) ||
        composer.tree.pageBreaks[second.id]?.contains(0) == true ||
        _cellBlocks.contains(second.id)) {
      return false;
    }
    final reference = viewport.width;
    final ctx = LengthContext(
      fontSize: em,
      rootFontSize: em,
      reference: reference,
    );
    double px(Length? l) => l == null || l.isAuto ? 0 : l.resolve(ctx);
    double margin(int i, bool top) {
      var value = 0.0;
      for (final node
          in composer.tree.source?.chainOfBlock(i) ??
              const <DisplayElement>[]) {
        if (node.firstBlock != i || node.lastBlock != i) continue;
        final b = sheet[node.styleId ?? 0].block.margin;
        value += px(top ? b?.top : b?.bottom);
      }
      return value;
    }

    final shift = margin(index + 1, true);
    if (shift >= 0) return false;
    VerticalFigure picture(int i) => verticalFigure(
      block: list[i],
      sourceIndex: i,
      tree: composer.tree,
      styles: sheet,
      viewport: Size(reference, _rawBand.height),
      fontSize: em,
      authoredVertical: false,
      standalone: false,
      allowDecoration: false,
    );
    final a = picture(index), b = picture(index + 1);
    if (a.size.isEmpty ||
        b.size.isEmpty ||
        a.side != VerticalImageSide.left ||
        b.side != VerticalImageSide.left) {
      return false;
    }
    final bottomMargin = margin(index, false);
    final y = a.size.height + bottomMargin + shift;
    if (y >= a.size.height || y + b.size.height <= 0) return false;
    final first = Offset(-a.size.width / 2, 0) & a.size;
    final next = Offset(-b.size.width / 2, y) & b.size;
    final area = first.expandToInclude(next);
    if (_exclusions.isNotEmpty) _nextBand();
    final ratio = compactImageScale(
      _available / area.width,
      _rawBand.height / area.height,
    );
    if (ratio == null && _start != null) _nextBand();
    final scale = math.min(
      1.0,
      math.min(_available / area.width, _rawBand.height / area.height),
    );
    final origin =
        Offset(_right - area.width * scale / 2, _rawBand.center.dy) -
        area.center * scale;
    Rect position(Rect r) => (origin + r.topLeft * scale) & (r.size * scale);
    _addImage(a.block, position(first));
    _addImage(b.block, position(next));
    _start ??= PageAnchor(
      blockId: list[index].id,
      utf16Offset: 0,
      affinity: LocatorAffinity.before,
    );
    _end = PageAnchor(
      blockId: second.id,
      utf16Offset: 0,
      affinity: LocatorAffinity.after,
    );
    _right -= area.width * scale + em * .32;
    _cursor++;
    return true;
  }
}
