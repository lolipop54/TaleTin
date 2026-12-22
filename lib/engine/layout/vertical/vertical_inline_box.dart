part of 'vertical_paginator.dart';

/// 先在标签自己的列高内排字。外列只看一个盒子，落页时展开成原文片段用于命中、选文与绘图。
class _InlineBoxInk extends VerticalInk {
  const _InlineBoxInk(this.width, this.content, this.children);
  final double width;
  final Rect content;
  @override
  double get em => width;
  final List<VerticalPiece> children;
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {}
}

extension _InlineBoxes on VerticalPaginator {
  void _inlineBoxes(
    int index,
    List<VerticalUnit> units,
    double em, {
    double? cellLength,
  }) {
    final nodes = composer.tree.inlineLayoutCandidates[index];
    if (nodes == null || composer.tree.frameLabels.contains(index)) return;
    final area = cellLength == null
        ? _mediaSize
        : Size(viewport.width, cellLength);
    final id = blocks[index].blockId;
    for (final node in nodes.reversed) {
      if (node.display.name != 'inlineBlock' || node.element.tag == 'img') {
        continue;
      }
      final spec = composer.styles?[node.element.styleId ?? 0];
      if (spec == null ||
          spec.block.float == FloatSpec.left ||
          spec.block.float == FloatSpec.right) {
        continue;
      }
      final range = node.element.ranges
          .where((r) => r.block == index)
          .firstOrNull;
      if (range == null) continue;
      final start = units.indexWhere((u) => u.start >= range.start);
      if (start < 0) continue;
      var end = start;
      while (end < units.length && units[end].start < range.end) {
        end++;
      }
      if (end <= start || units[end - 1].end > range.end) continue;
      final inside = units.sublist(start, end);
      if (inside.any((u) => u.text == '\n' && u.ink is VerticalMediaInk)) {
        continue;
      }
      final ctx = DisplayBoxLayout.context(
        spec,
        composer.options,
        area.height,
        authorTableCell: cellLength != null,
      );
      final m = DisplayBoxLayout.inlineMargin(spec, ctx);
      final lineHeight = spec.text.lineHeight?.resolvePx(
        fontSize: ctx.fontSize,
        rootFontSize: ctx.rootFontSize,
      );
      final natural = inside.fold(0.0, (w, u) => w + u.advance);
      final box = resolveBlockBox(spec.box, ctx);
      final sizing = BoxSizeResolver(
        ctx,
        spec.size,
        box,
        parentHeight: area.width,
      );
      // 首尾字在整形时已携带沿行内边距，计算内容尺寸时先扣除。
      final inset = (box?.insetLeft ?? 0.0) + (box?.insetRight ?? 0.0);
      final height = (sizing.width.use(math.max(0.0, natural - inset)) + inset)
          .clamp(1.0, math.max(1.0, area.height - m.horizontal))
          .toDouble();
      final advance = math.max(1.0, height + m.horizontal);
      final startSpace = m.top + (box?.insetTop ?? 0);
      final endSpace = m.bottom + (box?.insetBottom ?? 0);
      final strings = [for (final u in inside) u.text];
      final align = resolveBookAlignment(
        spec.block.textAlign?.name,
        spec.table.direction == 'rtl',
      );
      final children = <VerticalPiece>[];
      var width = 0.0;
      for (var i = 0; i < inside.length;) {
        final fit = fitVerticalColumn(
          inside,
          strings,
          i,
          height,
          justify: false,
          softBreaks: composer.tree.softBreaks[index],
        );
        var used = 0.0, w = em;
        for (final u in inside.getRange(i, fit.visibleEnd)) {
          used += u.advance;
          w = math.max(w, switch (u.ink) {
            _InlineBoxInk ink => ink.width,
            VerticalMediaInk ink => ink.figure.size.width,
            _ => u.ink.em,
          });
        }
        final y =
            math.max(0.0, height - used) *
            (align == 'center'
                ? 0.5
                : align == 'end' || align == 'right'
                ? 1.0
                : 0.0);
        // 两侧均分行高富余量；文字本身更宽时仍保留其实际尺寸。
        final pitch = math.max(w, lineHeight ?? w);
        width += pitch;
        final x = -width + (pitch - w) / 2;
        children.addAll(
          verticalColumnPieces(
            id,
            inside,
            Rect.fromLTRB(x, y, x + w, height),
            fit: fit,
          ),
        );
        i = fit.next;
      }
      // 内部文字仍须完整显示。按约束补足的留白和文字共用一个行内框。
      width = math.max(width, sizing.height.use(width));
      final total = math.max(1.0, width + startSpace + endSpace);
      if (total > area.width || children.isEmpty) continue;
      final content = Rect.fromLTWH(endSpace, m.left, width, height);
      units.replaceRange(start, end, [
        (
          start: inside.first.start,
          end: inside.last.end,
          text: '\ufffc',
          language: 'und',
          advance: advance,
          ink: _InlineBoxInk(total, content, [
            for (final p in children)
              (
                blockId: id,
                start: p.start,
                end: p.end,
                rect: p.rect.shift(content.topRight),
                gapBefore: p.gapBefore,
                ink: p.ink,
              ),
          ]),
        ),
      ]);
    }
  }
}
