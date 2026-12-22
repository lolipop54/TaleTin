part of 'vertical_paginator.dart';

extension _VerticalTitle on VerticalPaginator {
  // 短扉页的上下留白转向后可能比手机屏宽还大。只对同一外框内的
  // 短标题和末尾插图预算空间，普通章节、画册和分页指令保持原样。
  void _fitTitleSpacing() {
    final list = composer.content.blocks, tree = composer.tree;
    if (authoredVertical || list.length > 10 || list.length < 2) return;
    final ids = [
      for (int i = 0; i < list.length; i++)
        if (!tree.hiddenBlocks.contains(i) &&
            (!list[i].isContentless || list[i].kind == BlockKind.image))
          i,
    ];
    if (ids.length < 2 ||
        list[ids.last].kind != BlockKind.image ||
        ids.any((i) => tree.pageBreaks[list[i].id]?.contains(0) == true) ||
        ids
            .take(ids.length - 1)
            .any(
              (i) => list[i].runLength > 16 || list[i].kind == BlockKind.image,
            ) ||
        !ids.any(_titleCandidate)) {
      return;
    }
    var padding = 0.0, needed = 0.0;
    final frames = <int>{};
    for (final i in ids) {
      final flow = VerticalFlow(
        composer,
        i,
        viewport,
        rotate: true,
        local: false,
      );
      if (i == ids.first) frames.addAll(flow.layers.map((l) => l.id));
      if (i == ids.last && !flow.layers.any((l) => frames.contains(l.id))) {
        return;
      }
      padding += flow.leading + flow.trailing;
      final block = list[i], em = composer.sizeOf(block);
      if (i == ids.last) {
        final art = verticalFigure(
          block: block,
          sourceIndex: i,
          tree: tree,
          styles: composer.styles,
          viewport: viewport,
          fontSize: em,
          authoredVertical: false,
          standalone: false,
        );
        needed += art.size.width + em * .32;
      } else {
        final lines = _titleCandidate(i)
            ? block.runs
                  .map(
                    (r) => r.text.trim().replaceAll(RegExp(r'\s+'), '').length,
                  )
                  .fold(0, (a, b) => a + b)
            : 1;
        needed +=
            lines * em * composer.options.settings.lineHeight +
            composer.options.settings.paragraphGap;
      }
    }
    if (padding > 0) {
      composer.titleSpaceScale = ((viewport.width - needed) / padding).clamp(
        0.0,
        1.0,
      );
    }
  }

  bool _titleCandidate(int i) {
    if (authoredVertical || _bandCount != 1 || _localHorizontal(i)) {
      return false;
    }
    final b = composer.content.blocks[i];
    if (b.runLength > 40 || b.runs.isEmpty || b.inlineImages.isNotEmpty) {
      return false;
    }
    final style =
        composer.styles?[composer.tree.authorStyleIdFor(i) ?? b.styleId ?? 0];
    final width = style?.size.width;
    return width is EmLength &&
        width.value >= .8 &&
        width.value < 1.55 &&
        b.runs.any((r) => RegExp(r'[\u3400-\u9fff]').hasMatch(r.text));
  }

  // 一字宽的手排标题，每个横排行转成一列。带有纵长题签底图时，
  // 底图和字作为整体保留直立方向，避免把书里的花框横向拉伸。
  Future<bool> _titlePlate(int i) async {
    final b = composer.content.blocks[i], tree = composer.tree;
    final style = composer.styles![tree.authorStyleIdFor(i) ?? b.styleId ?? 0];
    final units = (await _withImages(
      i,
      composer.sizeOf(b),
      wrap: true,
    )).where((u) => u.text.trim().isNotEmpty).toList();
    if (units.length < 2) return false;
    // 未叠加样式的字形轮廓不携带 em，使用排版时的基础字号。
    final em = units.fold(
      0.0,
      (s, u) => math.max(s, u.ink.em > 0 ? u.ink.em : composer.sizeOf(b)),
    );
    if (em <= 0 || units.any((u) => u.advance > em * 1.6)) return false;
    final ctx = LengthContext(
      fontSize: em,
      rootFontSize: composer.fontSize,
      reference: viewport.height,
    );
    final box = resolveBlockBox(style.box, ctx);
    final pitch = math.max(
      em,
      style.text.lineHeight?.resolvePx(
            fontSize: em,
            rootFontSize: composer.fontSize,
          ) ??
          em * 1.35,
    );
    final verticalArt =
        box?.backgroundImage != null &&
        tree.chains[i].every((e) => e.first && e.last);
    if (verticalArt) {
      final outer = box!;
      final w = em + outer.insetLeft + outer.insetRight;
      final h = pitch * units.length + outer.insetTop + outer.insetBottom;
      if (_start != null && _available < w) _nextBand();
      final scale = math.min(
        1.0,
        math.min(_available / w, _bandRect.height / h),
      );
      final rect = Rect.fromCenter(
        center: Offset(_right / 2, _bandRect.center.dy),
        width: w * scale,
        height: h * scale,
      );
      _locals.add((
        rect: rect,
        box: outer,
        left: true,
        right: true,
        top: true,
        bottom: true,
      ));
      for (final (n, u) in units.indexed) {
        final y = rect.top + (outer.insetTop + (n + .5) * pitch) * scale;
        _appendPiece((
          blockId: b.id,
          start: u.start,
          end: u.end,
          rect: Rect.fromCenter(
            center: Offset(rect.center.dx, y),
            width: em * scale,
            height: em * scale,
          ),
          gapBefore: 0,
          ink: scale == 1 ? u.ink : VerticalScaledInk(u.ink, scale),
        ));
      }
      _right = rect.left;
      return true;
    }
    final flow = VerticalFlow(
      composer,
      i,
      _rawBand.size,
      rotate: true,
      local: false,
    );
    final required = units.length * pitch + flow.leading + flow.trailing;
    if (required > viewport.width) return false;
    if (_start != null && _right + .001 < required) _nextBand();
    _begin(i);
    _fragments.add(PageFragment.whole(blocks[i], y: _bandRect.top));
    for (final u in units) {
      final scale = math.min(1.0, _bandRect.height / u.advance);
      _appendPiece((
        blockId: b.id,
        start: u.start,
        end: u.end,
        rect: Rect.fromCenter(
          center: Offset(_right - pitch / 2, _bandRect.center.dy),
          width: em * scale,
          height: u.advance * scale,
        ),
        gapBefore: 0,
        ink: scale == 1 ? u.ink : VerticalScaledInk(u.ink, scale),
      ));
      _right -= pitch;
    }
    _finishBlock();
    return true;
  }
}
