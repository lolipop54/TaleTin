part of 'vertical_paginator.dart';

extension _VerticalSections on VerticalPaginator {
  // 一个标题在原文中仍是一个块。子块只改变列起点和外框，选文和书签
  // 继续使用同一块与原始偏移。跨页时交回分页器，避免长段独占一帧。
  Future<bool> _placeInlineRow(int index, double em) async {
    final block = composer.content.blocks[index];
    if (authoredVertical || block.inlineImages.isNotEmpty) return false;
    final flow = VerticalFlow(
      composer,
      index,
      _rawBand.size,
      rotate: true,
      local: false,
    );
    final area = flow.content(_rawBand);
    final row = composer.measurer.inlineColumnsForLayout(block, area.height);
    if (row == null ||
        row.segments.isEmpty ||
        row.height + flow.leading + flow.trailing > viewport.width) {
      return false;
    }
    final units = await _withImages(index, em, wrap: true, composeBoxes: false);
    final placed = <VerticalPiece>[];
    var cursor = 0;
    for (final part in row.segments) {
      while (cursor < units.length && units[cursor].end <= part.start) {
        cursor++;
      }
      final from = cursor;
      var used = 0.0;
      while (cursor < units.length && units[cursor].start < part.end) {
        if (units[cursor].start < part.start || units[cursor].end > part.end) {
          return false;
        }
        used += units[cursor++].advance;
      }
      if (from == cursor || used <= 0) continue;
      final scale = math.min(1.0, part.width / used);
      var y = area.top + part.left;
      for (final u in units.getRange(from, cursor)) {
        final size = math.min(row.height, u.ink.em * scale);
        final x = (part.top + (part.baseline - size * .82)).clamp(
          0.0,
          row.height - size,
        );
        placed.add((
          blockId: block.id,
          start: u.start,
          end: u.end,
          rect: Rect.fromLTWH(-x - size, y, size, u.advance * scale),
          gapBefore: 0,
          ink: scale == 1 ? u.ink : VerticalScaledInk(u.ink, scale),
        ));
        y += u.advance * scale;
      }
    }
    if (placed.isEmpty) return false;
    if (_start != null &&
        (_right < row.height + flow.leading + flow.trailing ||
            _exclusions.isNotEmpty)) {
      _nextBand();
    }
    _begin(index);
    _fragments.add(PageFragment.whole(blocks[index], y: area.top));
    for (final p in placed) {
      _appendPiece((
        blockId: p.blockId,
        start: p.start,
        end: p.end,
        rect: p.rect.translate(_right, 0),
        gapBefore: 0,
        ink: p.ink,
      ));
    }
    _right -= row.height;
    _finishBlock();
    return true;
  }

  // 独立空元素按源码锚点绘制。两侧浮动线与中间文字共用一列，
  // 不单独制造段落，也不改变原文位置。
  // 可见装饰自身就能占页。与横排使用同一原文锚点，不生成虚拟正文。
  void _markDecoration(int index) {
    _flow?.placed = true;
    if (_start != null) return;
    final source = composer.content.blocks;
    final atEnd = index >= source.length && source.isNotEmpty;
    _start = _end = PageAnchor(
      blockId: composer.tree.anchorBlockId(index),
      utf16Offset: atEnd ? source.last.runLength : 0,
      affinity: atEnd ? LocatorAffinity.after : LocatorAffinity.before,
    );
  }

  Iterable<int> _blockRules(int index, {bool closing = false}) sync* {
    final tree = composer.tree;
    var steps = 0;
    for (final node in tree.emptyBefore(index)) {
      if (++steps % 32 == 0) yield 0;
      if (_drawnRules.contains(node.element.id)) continue;
      final style = composer.styles?[node.element.styleId ?? 0];
      final grid = tree.emptyGrids[node.element.id];
      if (grid == null &&
          (style == null || style.box.isEmpty && !style.size.hasDimensions)) {
        continue;
      }
      final parent = tree.source?.element(node.element.parent ?? 0);
      final anchor = parent?.lastBlock == index - 1 ? index - 1 : index;
      if (closing && anchor == index) continue;
      final hasAnchor = anchor >= 0 && anchor < composer.content.blocks.length;
      final em = composer.fontSize;
      var area = _rawBand;
      final native =
          authoredVertical ||
          parent?.writingMode?.startsWith('vertical') == true;
      if (hasAnchor &&
          parent != null &&
          parent.tag != 'body' &&
          parent.tag != 'html') {
        area = VerticalFlow(
          composer,
          anchor,
          area.size,
          rotate: !native,
          local: false,
          stopAt: parent.id,
        ).content(area);
      }
      if (grid != null) {
        _drawnRules.add(node.element.id);
        // 全空表没有原文块。用相邻正文作定位，绘制与普通表相同的格线和底色。
        for (final page in verticalTablePages(
          grid,
          tree,
          composer.styles,
          area.size,
          em * .88,
          (_) => const [],
          options: composer.options,
          empty: node,
        )) {
          if (page == null) {
            yield 0;
            continue;
          }
          if (page.cells.isEmpty) continue;
          final used = page.bounds.width;
          if (_start != null && _available + .001 < used) {
            _nextBand();
            yield 0;
          }
          _markDecoration(index);
          _appendGrid(page, Offset(_right - area.width, area.top));
          _right -= used;
        }
        continue;
      }
      if (style == null) continue;
      final ctx = LengthContext(
        fontSize: em,
        rootFontSize: em,
        reference: native ? area.width : area.height,
      );
      double px(Length? l) => l == null || l.isAuto ? 0 : l.resolve(ctx);
      final box = resolveBlockBox(style.box, ctx);
      final m = style.block.margin;
      final left = px(native ? m?.top : m?.left),
          right = px(native ? m?.bottom : m?.right);
      final room = area.height - left - right;
      if (room <= 0) continue;
      final xEdges = (box?.insetLeft ?? 0.0) + (box?.insetRight ?? 0.0);
      final yEdges = (box?.insetTop ?? 0.0) + (box?.insetBottom ?? 0.0);
      final w =
          BoxSizeResolver.widthOf(
            ctx,
            style.size,
            box,
          ).use(native ? 0 : math.max(0, room - xEdges)) +
          xEdges;
      final h =
          BoxSizeResolver.heightOf(
            ctx,
            style.size,
            box,
            parentHeight: native ? area.height : area.width,
          ).use(native ? math.max(0, room - yEdges) : 0) +
          yEdges;
      final thick = math.min(area.width, native ? w : h);
      if (thick <= 0) continue;
      final extent = (native ? h : w).clamp(0.0, room);
      if (style.block.position == PositionSpec.absolute &&
          style.block.inset != null) {
        // 空色块和分隔线也能独立定位，不消耗后续正文的位置。
        if (box != null && extent > 0) {
          final size = Size(thick, extent);
          _markDecoration(index);
          _locals.add((
            rect: _absoluteOrigin(style, area, size, native) & size,
            box: native ? box : rotateBookBox(box),
            top: true,
            bottom: true,
            right: true,
            left: true,
          ));
        }
        _drawnRules.add(node.element.id);
        continue;
      }
      final side = style.block.float;
      final floating = side == FloatSpec.left || side == FloatSpec.right;
      final shift = side == FloatSpec.right
          ? room - extent
          : (native ? m?.top : m?.left)?.isAuto == true
          ? (room - extent) *
                ((native ? m?.bottom : m?.right)?.isAuto == true ? .5 : 1)
          : 0.0;
      var before = px(native ? m?.right : m?.top);
      if (floating && hasAnchor) {
        before += VerticalFlow(
          composer,
          anchor,
          _rawBand.size,
          rotate: !native,
          local: false,
        ).leading;
      }
      if (_start != null && _available + .001 < before + thick) {
        _nextBand();
        yield 0;
      }
      if (before > 0) {
        before = before.clamp(0.0, math.max(0.0, _available - thick));
      }
      final x = math.max(0.0, _right - before - thick);
      // 纯占位只改变下一列起点，不生成可选文字或不可见的绘制对象。
      if (box != null && extent > 0) {
        _markDecoration(index);
        _locals.add((
          rect: Rect.fromLTWH(x, area.top + left + shift, thick, extent),
          box: native ? box : rotateBookBox(box),
          top: true,
          bottom: true,
          right: true,
          left: true,
        ));
      }
      _drawnRules.add(node.element.id);
      if (!floating) _right = x - px(native ? m?.left : m?.bottom);
    }
  }

  Iterable<int> _sections(
    int index,
    List<VerticalUnit> units,
    double size,
  ) sync* {
    final tree = composer.tree;
    final block = composer.content.blocks[index];
    final forced = tree.pageBreaks[block.id] ?? const <int>{};
    final cuts = {
      0,
      ...tree.textCuts(index, 0, block.runLength),
      ...forced.where((o) => o > 0 && o < block.runLength),
      block.runLength,
    }.toList()..sort();
    var at = 0;
    for (int i = 1; i < cuts.length; i++) {
      final start = cuts[i - 1], end = cuts[i];
      final lo = at;
      while (at < units.length && units[at].start < end) {
        at++;
      }
      if (lo == at) continue;
      if (start > 0 && forced.contains(start) && _start != null) {
        _flush(tail: true);
      }
      final group = units.sublist(lo, at);
      if (!tree.flows.containsKey(index)) {
        _begin(index, range: (start, end));
        yield* _placeColumns(
          index,
          block,
          group,
          [for (final u in group) u.text],
          size,
          sectionStyle: block.styleId ?? 0,
        );
        if (_hasTail) yield* _blockRules(_cursor, closing: true);
        _finish();
        continue;
      }
      final chain = tree.chainOf(index, sourceOffset: start, sourceEnd: end);
      final id = chain.lastOrNull?.styleId ?? block.styleId ?? 0;
      final em = group.fold<double>(0, (v, u) => math.max(v, u.ink.em));
      _begin(index, range: (start, end));
      yield* _placeColumns(
        index,
        block,
        group,
        [for (final u in group) u.text],
        em > 0 ? em : size,
        sectionStyle: id,
      );
      _sectionRules(index, end);
      _finish();
    }
  }

  // 空 span 也可能带边框（例如章标题尾部的短虚线）。
  void _sectionRules(int index, int end) {
    if (authoredVertical) return;
    final tree = composer.tree;
    final nodes = [
      for (final n in tree.inlineEmpty[index] ?? const <DisplayNode>[])
        if (n.element.anchorOffset == end) n,
      if (end == composer.content.blocks[index].runLength)
        for (final n in tree.emptyBefore(index + 1))
          if (tree.source?.elements[n.element.parent ?? 0].lastBlock == index)
            n,
    ];
    for (final node in nodes) {
      if (!_drawnRules.add(node.element.id)) continue;
      final style = composer.styles?[node.element.styleId ?? 0];
      if (style == null || style.box.isEmpty) continue;
      final band = _bandRect;
      final em = composer.fontSize;
      final ctx = LengthContext(
        fontSize: em,
        rootFontSize: em,
        reference: band.height,
      );
      final box = resolveBlockBox(style.box, ctx);
      if (box == null) continue;
      final width = style.size.width;
      final height = style.size.height;
      final extent = width == null || width.isAuto
          ? band.height
          : width.resolve(ctx).clamp(0.0, band.height);
      final y = style.block.margin?.left?.isAuto == true
          ? style.block.margin?.right?.isAuto == true
                ? band.center.dy - extent / 2
                : band.bottom - extent
          : band.top;
      final thick = math.min(
        _available,
        box.insetTop +
            box.insetBottom +
            (height == null || height.isAuto ? 0.0 : height.resolve(ctx)),
      );
      if (thick <= 0 || extent <= 0) continue;
      _locals.add((
        rect: Rect.fromLTWH(_right - thick, y, thick, extent),
        box: rotateBookBox(box),
        top: true,
        bottom: true,
        right: true,
        left: true,
      ));
      _right -= thick;
    }
  }
}
