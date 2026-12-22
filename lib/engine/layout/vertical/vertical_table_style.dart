part of 'vertical_table.dart';

typedef VerticalCellText = ({
  String blockId,
  List<VerticalUnit> units,
  bool justify,
});
typedef VerticalTablePage = ({
  List<VerticalPiece> pieces,
  List<VerticalTableCellBox> cells,
  List<VerticalFrame> frames,
  List<VerticalPiece> repeated,
  VerticalTableView? view,
  Rect bounds,
});

// 网格转向前先沿用横排解析 CSS 和边框冲突。列宽在竖排中作为格高。
class _TableStyle {
  _TableStyle(
    DisplayTableGrid display,
    LayoutOptions options,
    StyleTable? sheet,
    this.height,
  ) {
    if (sheet == null || display.element == null) return;
    final table = display.table;
    final spec = sheet[display.element!.element.styleId ?? 0];
    final ctx = DisplayBoxLayout.context(spec, options, height);
    rtl = spec.table.direction == 'rtl';
    outer = resolveBlockBox(spec.box, ctx);
    final (start, inner, _) = DisplayBoxLayout.tableInlineOffsets(
      spec,
      options,
      height,
      outer,
    );
    final left = outer?.insetLeft ?? 0.0, right = outer?.insetRight ?? 0.0;
    // 浮表原本贴边绕排。靠外的边线画在格子边上，仍为显式内边距留位。
    final floating =
        spec.block.float?.name == 'left' || spec.block.float?.name == 'right';
    final leading = floating ? outer?.padLeft ?? 0.0 : left;
    final trailing = floating ? outer?.padRight ?? 0.0 : right;
    height = inner.clamp(1.0, math.max(1.0, height - leading - trailing));
    final maxOffset = math.max(0.0, ctx.reference - height - trailing);
    offset = spec.block.float?.name == 'right'
        ? maxOffset
        : (start + leading).clamp(0.0, maxOffset);
    final margin = spec.block.margin;
    final top = margin?.top, bottom = margin?.bottom;
    before = top == null || top.isAuto ? 0 : top.resolve(ctx);
    after = bottom == null || bottom.isAuto ? 0 : bottom.resolve(ctx);
    fixed = spec.table.tableLayout == 'fixed';
    autoWidth = !fixed && (spec.size.width?.isAuto ?? true);
    final fractions = tableColumnFractions(table, height, options, sheet);
    if (fractions != null) {
      for (final (i, fraction) in fractions.indexed) {
        specified[i] = fraction * height;
      }
    }
    collapse = spec.table.borderCollapse == 'collapse';
    if (!collapse) {
      final x = spec.table.borderSpacing, y = spec.table.borderSpacingY ?? x;
      inlineGap = (x?.resolve(ctx) ?? 0.0).clamp(
        0.0,
        height / (table.columns + 1),
      );
      crossGap = (y?.resolve(ctx) ?? 0.0).clamp(0.0, options.contentWidth / 2);
    }
    enabled =
        !spec.box.isEmpty || !spec.table.isEmpty || spec.size.hasDimensions;

    final boxes = resolveTableCellBoxes(
      display,
      sheet,
      options,
      height,
      collapse,
    );
    for (final (i, cell) in table.cells.indexed) {
      final style = sheet[display.cells[cell]?.element.styleId ?? 0];
      final size = style.size.width;
      if (boxes[i] case final box?) cells[cell] = rotateBookBox(box);
      align[cell] = style.block.textAlign?.name ?? spec.block.textAlign?.name;
      if (style.text.whiteSpace?.name == 'nowrap') noWrap.add(cell);
      across[cell] = style.text.verticalAlign?.toString();
      if (boxes[i] != null ||
          style.box.border != null ||
          size != null ||
          align[cell] != null ||
          across[cell] != null) {
        enabled = true;
      }
      if (cell.columnSpan == 1 &&
          (!fixed || cell.row == 0 && fractions == null)) {
        final c = DisplayBoxLayout.context(
          style,
          options,
          height,
          authorTableCell: true,
        );
        final low = style.size.minWidth, high = style.size.maxWidth;
        if (low != null && !low.isAuto) {
          lower[cell.column] = math.max(
            lower[cell.column] ?? 0.0,
            low.resolve(c),
          );
        }
        if (high != null && !high.isAuto) {
          upper[cell.column] = math.min(
            upper[cell.column] ?? height,
            high.resolve(c),
          );
        }
        if (size != null && !size.isAuto) {
          specified[cell.column] = math.max(
            specified[cell.column] ?? 0.0,
            size.resolve(c),
          );
        }
      }
    }
    if (collapse) {
      final grid = resolveTableGrid(display, sheet, options, height, boxes);
      grid.resolve((horizontal, at, start, end, border, neighbours) {
        for (final n in neighbours) {
          (edges[table.cells[n.cell]] ??= []).add((
            n.side,
            start.round(),
            end.round(),
            border,
          ));
        }
      });
    }
  }
  double height;
  double inlineGap = 0, crossGap = 0;
  bool fixed = false, autoWidth = false;
  final lower = <int, double>{}, upper = <int, double>{};
  bool enabled = false, rtl = false, collapse = false;
  double offset = 0, before = 0, after = 0;
  BlockBox? outer;
  final cells = <ContentTableCell, BlockBox>{};
  final align = <ContentTableCell, String?>{},
      across = <ContentTableCell, String?>{};
  final noWrap = <ContentTableCell>{};
  final specified = <int, double>{};
  final edges = <ContentTableCell, List<(int, int, int, CollapsedBorder)>>{};

  // 仅对能一次放下的自动宽度表按内容收紧。跨格只分配还缺少的长度。
  void measureCell(
    List<double> lengths,
    ContentTableCell cell,
    double text,
    double pad,
  ) {
    final box = cells[cell];
    final required =
        text +
        (box?.insetTop ?? pad) +
        (box?.insetBottom ?? pad) +
        inlineGap +
        .01;
    final end = cell.column + cell.columnSpan;
    final used = lengths.getRange(cell.column, end).fold(0.0, (a, b) => a + b);
    if (used >= required) return;
    for (var i = cell.column; i < end; i++) {
      lengths[i] += (required - used) / cell.columnSpan;
    }
  }

  bool fitContent(
    List<double> lengths,
    DisplayTableGrid display,
    StyleTable sheet,
    LayoutOptions options,
    double fullHeight,
  ) {
    var total = 0.0;
    for (var i = 0; i < lengths.length; i++) {
      lengths[i] = math.max(
        lower[i] ?? 0.0,
        math.min(
          upper[i] ?? double.infinity,
          math.max(specified[i] ?? 0.0, lengths[i]),
        ),
      );
      total += lengths[i];
    }
    if (total >= height || total <= 0) return false;
    final spec = sheet[display.element!.element.styleId ?? 0];
    final ctx = DisplayBoxLayout.context(spec, options, fullHeight);
    final width = BoxSizeResolver.widthOf(
      ctx,
      spec.size,
      outer,
    ).constrain(total);
    if (width < total || width >= height) return false;
    offset += DisplayBoxLayout.tableWidthOffset(
      spec,
      options,
      fullHeight,
      outer,
      initialWidth: height,
      finalWidth: width,
    );
    height = width;
    return true;
  }

  void divide(List<double> minimums, List<double> weights, int start) {
    if (fixed) weights.fillRange(0, weights.length, 1);
    if (specified.isEmpty && lower.isEmpty && upper.isEmpty) return;
    final requested = [
      for (final (i, m) in minimums.indexed)
        math.max(
          m,
          math.max(
            lower[start + i] ?? 0.0,
            math.min(specified[start + i] ?? 0.0, upper[start + i] ?? height),
          ),
        ),
    ];
    final total = minimums.fold(0.0, (a, b) => a + b);
    final add = requested.fold(0.0, (a, b) => a + b) - total;
    final factor = add <= 0 ? 0.0 : ((height - total) / add).clamp(0.0, 1.0);
    for (var i = 0; i < weights.length; i++) {
      minimums[i] += (requested[i] - minimums[i]) * factor;
      if (specified.containsKey(start + i)) weights[i] = 0;
    }
    if (weights.every((w) => w == 0)) weights.fillRange(0, weights.length, 1);
  }
}

VerticalFrame _frame(Rect rect, BlockBox box, {bool edges = true}) => (
  rect: rect,
  box: box,
  top: edges,
  right: edges,
  bottom: edges,
  left: edges,
);

BlockBox _edgeBox(int side, CollapsedBorder border, double zoom) {
  double w(int i) => side == i ? border.width * zoom : 0;
  return BlockBox(
    background: null,
    borderColors: List.filled(4, border.color),
    borderStyles: List.filled(4, border.style),
    borderTop: w(0),
    borderRight: w(1),
    borderBottom: w(2),
    borderLeft: w(3),
    padTop: 0,
    padRight: 0,
    padBottom: 0,
    padLeft: 0,
    shadows: const [],
  );
}

class _ColumnStops {
  final _stops = <int, double>{};
  final _prefix = <String, double>{};
  void measure(ContentTableCell cell, VerticalCellText text, double height) {
    var prefix = 0.0;
    for (final unit in text.units) {
      final cut = unit.text.indexOf(cell.alignChar!);
      if (cut >= 0) {
        var ink = unit.ink;
        if (ink is VerticalStyleInk) ink = ink.inner;
        if (cut > 0) {
          prefix += ink is VerticalTextInk
              ? VerticalTextInk(unit.text.substring(0, cut), ink.style).width
              : unit.advance * cut / unit.text.length;
        }
        break;
      }
      prefix += unit.advance;
    }
    _prefix[text.blockId] = prefix;
    _stops[cell.column] = math.max(
      _stops[cell.column] ?? 0.0,
      math.max(prefix, tableCharacterOffset(cell, height)),
    );
  }

  double inset(
    ContentTableCell cell,
    VerticalCellText text,
    double budget,
    Iterable<VerticalUnit> line,
  ) {
    final room = budget - line.fold(0.0, (v, u) => v + u.advance);
    return math.min(
      math.max(room, 0.0),
      _stops[cell.column]! - _prefix[text.blockId]!,
    );
  }
}

/// 行组在当前页仅画一次，不能按单元格重复拉伸。重复表头单独裁取。
class _TableBackgrounds {
  final _layers = <int, List<({int first, int end, BlockBox box})>>{};
  _TableBackgrounds(
    DisplayTableGrid display,
    StyleTable? styles,
    LayoutOptions options,
    double height,
  ) {
    if (styles == null || display.rows.length != display.table.rows) return;
    for (final layer in tableBackgrounds(display, styles, options, height)) {
      for (var i = layer.first; i < layer.end; i++) {
        (_layers[i] ??= []).add(layer);
      }
    }
  }
  void paint(
    List<VerticalFrame> frames,
    List<int> rows,
    List<double> axes,
    int row,
    int start,
    int end,
    Rect bounds,
    Rect Function(Rect) project,
    double gap,
  ) {
    if (_layers.isEmpty) return;
    for (var i = row; i < rows.length - 1 && rows[i] < end; i++) {
      final list = _layers[i];
      if (list == null) continue;
      for (final layer in list) {
        if (i != row && layer.first != i) continue;
        final a = math.max(start, rows[layer.first]),
            b = math.min(end, rows[layer.end]);
        final rect = Rect.fromLTRB(
          bounds.right - axes[b] + axes[start] + gap / 2,
          bounds.top,
          bounds.right - axes[a] + axes[start] - gap / 2,
          bounds.bottom,
        );
        if (!rect.isEmpty) {
          frames.add(
            _frame(project(rect), rotateBookBox(layer.box), edges: false),
          );
        }
      }
    }
  }
}

/// 竖排中汉字以列中心为基线。整行用第一列最靠内的基线，
/// 调整前先把额外宽度算入行轨，避免挤到下一行。
Map<ContentTableCell, double> _cellBaselineShifts(
  Map<ContentTableCell, List<VerticalPiece>> content,
  _TableStyle author,
  List<double> widths,
) {
  final distance = <ContentTableCell, double>{}, target = <int, double>{};
  for (final entry in content.entries) {
    final c = entry.key;
    if (author.across[c] != 'baseline' || entry.value.isEmpty) continue;
    final x = -entry.value.first.rect.center.dx;
    distance[c] = x;
    target[c.row] = math.max(target[c.row] ?? 0, x);
  }
  for (final c in distance.keys) {
    final dx = target[c.row]! - distance[c]!;
    distance[c] = dx;
    if (dx <= 0) continue;
    final occupied =
        content[c]!.fold(0.0, (n, p) => math.max(n, -p.rect.left)) +
        dx +
        (author.cells[c]?.insetLeft ?? 0);
    final end = c.row + c.rowSpan;
    final room = widths.getRange(c.row, end).fold(0.0, (a, b) => a + b);
    if (occupied > room) widths[end - 1] += occupied - room;
  }
  return distance;
}

// 自动表宽也要为首字前的空白留位，否则表宽刚好装下文字时会挤掉缩进。
double? _cellIndent(
  ComputedStyle? paragraph,
  ComputedStyle? cellStyle,
  LayoutOptions options,
  double available,
  ContentTableCell cell,
) {
  final indent = paragraph?.block.textIndent ?? cellStyle?.block.textIndent;
  if (indent == null || indent.isAuto || cell.alignChar != null) return null;
  final ctx = DisplayBoxLayout.context(
    paragraph ?? cellStyle!,
    options,
    available,
    authorTableCell: true,
  );
  return math.max(0.0, indent.resolve(ctx));
}
