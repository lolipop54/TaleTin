part of 'vertical_paginator.dart';

extension _TextFloat on VerticalPaginator {
  void _clearFloats(ClearSpec? clear) {
    if (clear == null || clear == ClearSpec.none) return;
    for (final r in _exclusions) {
      if (clear == ClearSpec.both ||
          (r.top <= _rawBand.top) == (clear == ClearSpec.left)) {
        _right = math.min(_right, r.left);
      }
    }
    _exclusions.removeWhere((r) => r.left >= _right);
  }

  // 段首浮动文字独占自己的位置。仅剩余的字参与正文列宽计算。
  int _dropInitial(int index, List<VerticalUnit> units, double em) {
    if (authoredVertical || units.length < 2 || units.first.start != 0) {
      return 0;
    }
    final candidates = composer.tree.inlineLayoutCandidates[index];
    if (candidates == null) return 0;
    for (final node in candidates) {
      final style = composer.styles?[node.element.styleId ?? 0];
      final side = style?.block.float;
      if (style == null || side != FloatSpec.left && side != FloatSpec.right) {
        continue;
      }
      final r = node.element.ranges
          .where((r) => r.block == index && r.start == 0)
          .firstOrNull;
      if (r == null || r.end >= units.last.end) continue;
      final n = units.indexWhere((u) => u.start >= r.end);
      if (n <= 0 || units[n - 1].end != r.end) continue;
      final head = units.take(n);
      if (head.any((u) => u.text == '\n' || u.ink is VerticalMediaInk)) {
        continue;
      }
      final w = head.fold(em, (v, u) => math.max(v, u.ink.em));
      final h = head.fold(0.0, (v, u) => v + u.advance);
      if (h > _bandRect.height * .6 || w > _mediaSize.width) continue;
      if (_available < w && _start != null) _nextBand();
      final ctx = LengthContext(
        fontSize: w,
        rootFontSize: composer.fontSize,
        reference: _bandRect.height,
      );
      final margin = style.block.margin;
      double px(Length? x) =>
          x == null || x.isAuto ? 0 : math.max(0, x.resolve(ctx));
      final top = side == FloatSpec.left;
      final band = _bandRect;
      final taken = h + px(margin?.left) + px(margin?.right);
      if (taken >= band.height - em || _exclusions.isNotEmpty) return 0;
      var y = (top ? band.top : band.bottom - taken) + px(margin?.left);
      final block = composer.content.blocks[index];
      _fragments.add(PageFragment.whole(blocks[index], y: y));
      for (final u in head) {
        _appendPiece((
          blockId: block.id,
          start: u.start,
          end: u.end,
          rect: Rect.fromLTWH(_right - w, y, w, u.advance),
          ink: u.ink,
          gapBefore: 0,
        ));
        y += u.advance;
      }
      _exclusions.add(
        Rect.fromLTWH(
          _right - w,
          top ? _rawBand.top : band.bottom - taken,
          w,
          top
              ? band.top - _rawBand.top + taken
              : _rawBand.bottom - band.bottom + taken,
        ),
      );
      return n;
    }
    return 0;
  }

  // 短浮框先试排全部段落。放不下、含图或含表时交回原流程分页。
  Future<bool> _floatText(
    int index,
    List<DisplayElement> chain,
    double em,
  ) async {
    final styles = composer.styles;
    if (styles == null) return false;
    for (final e in chain.reversed) {
      if (e.firstBlock != index ||
          e.lastBlock == null ||
          e.lastBlock! < index) {
        continue;
      }
      final style = styles[e.styleId ?? 0];
      final side = style.block.float;
      if (side != FloatSpec.left && side != FloatSpec.right) continue;
      final end = e.lastBlock!;
      final rows = composer.content.blocks;
      final ctx = LengthContext(
        fontSize: em,
        rootFontSize: composer.fontSize,
        reference: _rawBand.height,
      );
      final length = style.size.width;
      if (length == null || length.isAuto || end >= rows.length) return false;
      final box = resolveBlockBox(style.box, ctx);
      final border = box == null ? null : rotateBookBox(box);
      final inset = (border?.insetTop ?? 0) + (border?.insetBottom ?? 0);
      final sizes = BoxSizeResolver(
        ctx,
        style.size,
        box,
        parentHeight: _rawBand.width,
      );
      final extent = sizes.width.use(length.resolve(ctx)) + inset;
      double margin(Length? l) =>
          l == null || l.isAuto ? 0 : math.max(0, l.resolve(ctx));
      final m = style.block.margin;
      final begin = margin(m?.left), finish = margin(m?.right);
      final before = margin(m?.top), after = margin(m?.bottom);
      final taken = begin + extent + finish;
      if (extent <= inset || taken + em > _rawBand.height) return false;
      final placed = <VerticalPiece>[];
      var width = border?.insetRight ?? 0.0;
      for (var i = index; i <= end; i++) {
        final b = rows[i];
        if (b.inlineImages.isNotEmpty ||
            b.kind == BlockKind.image ||
            _cellBlocks.contains(b.id) ||
            composer.tree.hiddenBlocks.contains(i)) {
          return false;
        }
        final size = composer.sizeOf(b);
        final child =
            styles[composer.tree.authorStyleIdFor(i) ?? b.styleId ?? 0];
        final pitch = math.max(
          size,
          child.text.lineHeight?.resolvePx(
                fontSize: size,
                rootFontSize: composer.fontSize,
              ) ??
              style.text.lineHeight?.resolvePx(
                fontSize: size,
                rootFontSize: composer.fontSize,
              ) ??
              size * composer.options.settings.lineHeight,
        );
        final units = await _withImages(i, size, wrap: true);
        final text = [for (final u in units) u.text];
        for (int start = 0; start < units.length;) {
          final align = resolveBookAlignment(
            child.block.textAlign?.name ?? style.block.textAlign?.name,
            child.table.direction == 'rtl',
          );
          final indent = child.block.textIndent ?? style.block.textIndent;
          final shift =
              start == 0 &&
                  indent != null &&
                  !indent.isAuto &&
                  composer.measurer.allowsIndent(b, i, 0, false, indent, align)
              ? verticalFirstIndent(
                  indent.resolve(ctx.copyWith(reference: extent - inset)),
                  0,
                  extent - inset,
                  size,
                  inset: false,
                )
              : 0.0;
          final fit = fitVerticalColumn(
            units,
            text,
            start,
            extent - inset - shift,
            justify: false,
          );
          final h = units
              .getRange(start, fit.visibleEnd)
              .fold(0.0, (s, u) => s + u.advance);
          if (h > extent - inset + .01) return false;

          final y =
              (border?.insetTop ?? 0) +
              shift +
              (extent - inset - h - shift) *
                  (align == 'center'
                      ? .5
                      : align == 'right'
                      ? 1
                      : 0);
          width += pitch;
          if (width > viewport.width) return false;
          placed.addAll(
            verticalColumnPieces(
              b.id,
              units,
              Rect.fromLTWH(-width, y, pitch, h),
              fit: fit,
            ),
          );
          start = fit.next;
        }
      }
      width += border?.insetLeft ?? 0;
      width = math.max(
        width,
        sizes.height.use(0) +
            (border?.insetLeft ?? 0) +
            (border?.insetRight ?? 0),
      );
      final outer = before + width + after;
      if (placed.isEmpty || outer > viewport.width) return false;
      if (outer > _available && _start != null) _nextBand();
      final top = side == FloatSpec.left;
      final y = top ? _rawBand.top : _rawBand.bottom - taken;
      Rect area() => Rect.fromLTWH(_right - outer, y, outer, taken);
      for (final old in _exclusions) {
        if (old.overlaps(area())) _right = math.min(_right, old.left);
      }
      if (_right < outer && _start != null) _nextBand();
      final rect = Rect.fromLTWH(
        _right - before - width,
        y + begin,
        width,
        extent,
      );
      if (border != null) {
        _locals.add((
          rect: rect,
          box: border,
          left: true,
          right: true,
          top: true,
          bottom: true,
        ));
      }
      for (var i = index; i <= end; i++) {
        _fragments.add(PageFragment.whole(blocks[i], y: y));
      }
      for (final p in placed) {
        _appendPiece((
          blockId: p.blockId,
          start: p.start,
          end: p.end,
          rect: p.rect.translate(rect.right, rect.top),
          ink: p.ink,
          gapBefore: p.gapBefore,
        ));
      }
      _exclusions.add(area());
      _cursor = end + 1;
      return true;
    }
    return false;
  }
}
