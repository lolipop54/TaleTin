import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/models/content_table.dart';
import '../../styles/computed_style.dart';
import '../../styles/style_table.dart';
import '../../styles/style_value.dart' show Length;
import '../display_tree.dart';
import '../box_size_resolver.dart';
import '../table_layout.dart'
    show
        tableBackgrounds,
        tableBreakRules,
        tableVisualColumn,
        tableColumnFractions,
        tableCharacterOffset,
        publicationTableCells,
        publicationRowExtents,
        DisplayTableGrid,
        resolveTableGrid,
        resolveTableCellBoxes;
import '../collapsed_table_borders.dart';
import '../display_box_layout.dart';
import '../layout_options.dart';
import '../measured_block.dart' show BlockBox;
import '../resolve_block_box.dart';
import 'vertical_frames.dart';
import 'vertical_annotations.dart';
import 'vertical_columns.dart';
import 'vertical_code.dart';
import 'vertical_media.dart';
import 'vertical_horizontal.dart';
import 'vertical_page.dart';
import 'vertical_typesetting.dart';

part 'vertical_table_style.dart';

/// 原表的列决定从上到下的带，原表的行决定从右到左的宽度。
/// 单元格每段的列先在自己的高度内排好，再按实际需要分配原行所占宽度。
Iterable<VerticalTablePage?> verticalTablePages(
  ContentTable original,
  DisplayTree tree,
  StyleTable? styles,
  Size viewport,
  double fontSize,
  List<VerticalCellText> Function(ContentTableCell cell) read, {
  required LayoutOptions options,
  VerticalCellText Function(VerticalCellText, double)? fitBoxes,
  double? firstWidth,
  double captionWidth = 0,
  DisplayNode? empty,
  Map<String, HorizontalRegion> horizontal = const {},
}) sync* {
  final display = publicationTableCells(original, tree, empty);
  final table = display.table;
  if (table.rows == 0 || table.columns == 0 || table.cells.isEmpty) return;
  final author = _TableStyle(display, options, styles, viewport.height);
  final fullHeight = viewport.height;
  final fullWidth = viewport.width;
  final outer = author.outer;
  final near = outer?.insetTop ?? 0.0, far = outer?.insetBottom ?? 0.0;
  final start = (author.before + near)
      .clamp(0.0, math.max(0.0, fullWidth - fontSize))
      .toDouble();
  final finish = (author.after + far)
      .clamp(0.0, math.max(0.0, fullWidth - fontSize - start))
      .toDouble();
  viewport = Size(math.max(1.0, fullWidth - start - finish), author.height);
  final pad = fontSize * .28;
  final step = fontSize * 1.36 + author.crossGap / 2;
  final maxBands = math.max(1, (viewport.height / (fontSize * 3)).floor());
  final text = {for (final cell in table.cells) cell: read(cell)};
  // 大图或公式必须完整保留。先按原尺寸量出整张表，再给书页一个等比预览。
  // null 表示仅推进测量，保留同一张表的列宽与跨行信息。
  var processed = 0;
  final media = <ContentTableCell, Size>{};
  for (final entry in text.entries) {
    if (++processed % 64 == 0) yield null;
    for (final block in entry.value) {
      final local = horizontal[block.blockId];
      if (local != null) {
        final old = media[entry.key] ?? Size.zero;
        final h = local.measured.lines.fold(0.0, (v, l) => v + l.height);
        media[entry.key] = Size(
          math.max(old.width, local.width),
          math.max(old.height, h),
        );
      }
      for (final unit in block.units) {
        if (unit.ink case final VerticalMediaInk ink) {
          final size = ink.figure.size;
          final old = media[entry.key] ?? Size.zero;
          media[entry.key] = Size(
            math.max(old.width, size.width),
            math.max(old.height, size.height),
          );
        }
      }
    }
  }
  final intact = media.entries.any(
    (e) =>
        e.value.width > step ||
        e.value.height + pad * 2 >
            viewport.height * e.key.columnSpan / table.columns,
  );
  final backdrops = _TableBackgrounds(
    display,
    styles,
    options,
    viewport.height,
  );
  if (backdrops._layers.isNotEmpty) author.enabled = true;
  final fill = <ContentTableCell, Color?>{};
  for (final cell in table.cells) {
    var node = display.cells[cell];
    while (node != null) {
      final color =
          styles?[node.element.styleId ?? 0].box.background?.color?.argb;
      if (color != null) {
        fill[cell] = Color(color);
        break;
      }
      if (node.element.role == 'table') break;
      node = node.parent;
    }
  }

  // 带太多时优先在合并格之外分页。跨过整个页高的合并格仍保留其原位置，
  // 文字在第一个可见片段中重排，后续带只画该格的延续区域。
  for (var firstBand = 0; firstBand < table.columns;) {
    var lastBand = intact
        ? table.columns
        : math.min(firstBand + maxBands, table.columns);
    while (lastBand > firstBand + 1 &&
        lastBand < table.columns &&
        table.cells.any(
          (c) => c.column < lastBand && c.column + c.columnSpan > lastBand,
        )) {
      lastBand--;
    }
    final visible = table.cells
        .where(
          (c) => c.column < lastBand && c.column + c.columnSpan > firstBand,
        )
        .toList();
    final minBand = math.min(
      fontSize * 2.2,
      viewport.height / (lastBand - firstBand),
    );
    final weights = List<double>.filled(lastBand - firstBand, 1);
    final preferred =
        firstBand == 0 &&
            lastBand == table.columns &&
            media.isEmpty &&
            author.autoWidth &&
            author.specified.isEmpty &&
            empty == null
        ? List<double>.filled(weights.length, minBand)
        : null;
    for (final cell in visible) {
      if (cell.column < firstBand) continue;
      var advance = 0.0, longest = 0.0;
      for (final block in text[cell]!) {
        final length = block.units.fold(0.0, (n, u) => n + u.advance);
        advance += length;
        if (preferred != null) {
          final index = tree.blockIndexById[block.blockId];
          final indent = _cellIndent(
            styles?[tree.authorStyleIdFor(index) ?? 0],
            styles?[display.cells[cell]?.element.styleId ?? 0],
            options,
            viewport.height,
            cell,
          );
          longest = math.max(longest, length + (indent ?? 0));
        }
      }
      if (preferred != null) {
        author.measureCell(preferred, cell, longest, pad);
      }
      if (cell.columnSpan == 1 && author.noWrap.contains(cell)) {
        final box = author.cells[cell];
        final extent =
            advance + (box?.insetTop ?? pad) + (box?.insetBottom ?? pad) + .01;
        author.specified[cell.column] = math.max(
          author.specified[cell.column] ?? 0.0,
          extent,
        );
      }
      final weight =
          math.sqrt(math.max(1.0, advance / (fontSize * 3))) / cell.columnSpan;
      for (
        var b = cell.column;
        b < math.min(lastBand, cell.column + cell.columnSpan);
        b++
      ) {
        weights[b - firstBand] = math.max(weights[b - firstBand], weight);
      }
    }

    final minimums = List<double>.filled(weights.length, minBand);
    if (preferred != null &&
        author.fitContent(preferred, display, styles!, options, fullHeight)) {
      viewport = Size(viewport.width, author.height);
      minimums.setAll(0, preferred);
    }
    if (intact) {
      // 图高超过整页时，能滚动的整表也要给旁边的文字带留下阅读空间。
      // 否则每列只装得下一字，表头和说明会散成横向的一串单字。
      for (final cell in visible) {
        var textHeight = 0.0;
        for (final block in text[cell]!) {
          for (final unit in block.units) {
            if (unit.ink is! VerticalMediaInk) textHeight += unit.advance;
          }
        }
        final needed =
            (math.min(fontSize * 10, textHeight) + 2 * pad + .01) /
            cell.columnSpan;
        for (var i = cell.column; i < cell.column + cell.columnSpan; i++) {
          minimums[i] = math.max(minimums[i], needed);
        }
      }
      for (final entry in media.entries) {
        final cell = entry.key;
        final needed = (entry.value.height + 2 * pad) / cell.columnSpan;
        for (var i = cell.column; i < cell.column + cell.columnSpan; i++) {
          minimums[i] = math.max(minimums[i], needed);
        }
      }
    }
    if (!intact || author.fixed) author.divide(minimums, weights, firstBand);
    final totalWeight = weights.fold(0.0, (a, b) => a + b);
    final extra = math.max(
      0.0,
      viewport.height - minimums.fold(0.0, (s, n) => s + n),
    );
    final lengths = [
      for (final (i, w) in weights.indexed)
        minimums[i] + extra * w / totalWeight,
    ];
    // 有上限的列只占指定长度，其余空间让给还能扩展的列。
    if (author.upper.isNotEmpty) {
      for (var pass = 0; pass < lengths.length; pass++) {
        var left = 0.0;
        final free = <int>[];
        for (final (i, v) in lengths.indexed) {
          final limit = math.max(
            minimums[i],
            author.upper[firstBand + i] ?? double.infinity,
          );
          if (v > limit) {
            left += v - limit;
            lengths[i] = limit;
          }
          if (v < limit) free.add(i);
        }
        if (free.isEmpty || left == 0) break;
        for (final i in free) {
          lengths[i] += left / free.length;
        }
      }
    }
    final bands = [0.0];
    for (final length in author.rtl ? lengths.reversed : lengths) {
      bands.add(bands.last + length);
    }
    final gap = math.min(author.inlineGap, minBand * .5) * .5;
    final bandOrigin = author.rtl ? table.columns - lastBand : firstBand;
    int visual(ContentTableCell c) =>
        tableVisualColumn(c, table.columns, author.rtl) - bandOrigin;
    double startOf(ContentTableCell c) =>
        bands[visual(c).clamp(0, lengths.length)] + gap;
    double endOf(ContentTableCell c) =>
        bands[(visual(c) + c.columnSpan).clamp(0, lengths.length)] - gap;
    final alignment = _ColumnStops();
    for (final cell in visible) {
      if (cell.alignChar != null) {
        for (final t in text[cell]!) {
          alignment.measure(cell, t, endOf(cell) - startOf(cell));
        }
      }
    }
    final tracks = List<int>.filled(table.rows, 2);
    final rowWidths = List<double>.filled(table.rows, 2 * step);
    final arranged = <ContentTableCell, List<VerticalPiece>>{};
    for (final cell in visible) {
      if (++processed % 32 == 0) yield null;
      final top = startOf(cell), bottom = endOf(cell);
      final box = author.cells[cell];
      final inset =
          author.crossGap / 2 +
          math.min(box?.insetRight ?? pad, (bottom - top) * .35);
      final before = math.min(box?.insetTop ?? pad, (bottom - top) * .35);
      final after = math.min(box?.insetBottom ?? pad, (bottom - top) * .35);
      final bodyHeight = bottom - top - before - after;
      final pieces = <VerticalPiece>[];
      var cursor = 0.0;
      if (cell.column >= firstBand) {
        for (final raw in text[cell]!) {
          final block = fitBoxes?.call(raw, bodyHeight) ?? raw;
          final local = horizontal[block.blockId];
          if (local != null) {
            // 局部横排按完整矩形占位，过宽时沿用含公式表格的整表预览。
            final x = -cursor - inset - local.width;
            var y = top + before;
            for (final (i, l) in local.measured.lines.indexed) {
              if (!l.isDisplayBlank) {
                pieces.add(local.piece(i, Offset(x, y), l.height));
              }
              y += l.height;
            }
            cursor += (local.width / step).ceil() * step;
            continue;
          }
          final strings = [for (final unit in block.units) unit.text];
          final source = tree.blockIndexById[block.blockId];
          final style = styles?[tree.authorStyleIdFor(source) ?? 0];
          final hyphens = style?.text.hyphens;
          // 只有独立子段落才应用段距，不能对每个文本块重复应用 td 的边距。
          final nested =
              source != null &&
              tree.source?.ownerOfBlock(source)?.id !=
                  display.cells[cell]?.element.id;
          final margin = nested ? style?.block.margin : null;
          final align = resolveBookAlignment(
            (nested ? style?.block.textAlign?.name : null) ??
                author.align[cell],
            style?.table.direction == 'rtl',
          );
          final firstIndent = _cellIndent(
            style,
            styles?[display.cells[cell]?.element.styleId ?? 0],
            options,
            bodyHeight,
            cell,
          );
          final em = math.max(fontSize, block.units.firstOrNull?.ink.em ?? 0.0);
          final lineHeight = style?.text.lineHeight?.resolvePx(
            fontSize: em,
            rootFontSize: options.settings.fontSize.toDouble(),
          );

          double spacing(Length? length) =>
              length == null || length.isAuto || style == null
              ? 0.0
              : length.resolve(
                  DisplayBoxLayout.context(
                    style,
                    options,
                    bodyHeight,
                    authorTableCell: true,
                  ),
                );
          cursor = math.max(0, cursor + spacing(margin?.top));
          for (var start = 0; start < strings.length;) {
            final indent = start == 0 && firstIndent != null
                ? verticalFirstIndent(
                    firstIndent,
                    0,
                    bodyHeight,
                    em,
                    inset: true,
                  )
                : verticalCodeInset(block.units, start, bodyHeight);
            final fitted = fitVerticalColumn(
              block.units,
              strings,
              start,
              bodyHeight - indent,
              hyphenate: hyphens == "auto",
              softBreaks: tree.softBreaks[source],
              justify:
                  block.justify &&
                  cell.alignChar == null &&
                  align != 'center' &&
                  align != 'right' &&
                  align != 'end',
            );
            final line = block.units.getRange(start, fitted.end);

            final fraction = align == 'center'
                ? 0.5
                : align == 'right' || align == 'end'
                ? 1.0
                : 0.0;
            final offset = start == 0 && cell.alignChar != null
                ? alignment.inset(cell, block, bodyHeight - indent, line)
                : fraction == 0
                ? 0.0
                : fraction *
                      math.max(
                        0.0,
                        bodyHeight -
                            indent -
                            line.fold(0.0, (sum, u) => sum + u.advance),
                      );
            var bodyWidth = fontSize;
            var extraSide = 0.0;
            for (final unit in line) {
              bodyWidth = math.max(bodyWidth, unit.ink.em);
              if (unit.ink case final VerticalMediaInk ink) {
                bodyWidth = math.max(bodyWidth, ink.figure.size.width);
              }
              extraSide = math.max(extraSide, unit.ink.sideSpace * fontSize);
            }
            final columnWidth = bodyWidth + extraSide * 2;
            final centerX = -cursor - inset - columnWidth / 2;
            for (final piece in verticalColumnPieces(
              block.blockId,
              block.units,
              Rect.fromLTWH(
                centerX - bodyWidth / 2,
                top + before + indent + offset,
                bodyWidth,
                bodyHeight - indent - offset,
              ),
              fit: fitted,
            )) {
              if (piece.ink case final VerticalMediaInk ink) {
                final frame = Rect.fromCenter(
                  center: piece.rect.center,
                  width: ink.figure.size.width,
                  height: piece.rect.height,
                );
                pieces.add((
                  blockId: piece.blockId,
                  start: piece.start,
                  end: piece.end,
                  rect: frame,
                  gapBefore: piece.gapBefore,
                  ink: piece.ink,
                ));
              } else {
                pieces.add(piece);
              }
            }
            start = fitted.next;
            cursor += lineHeight == null
                ? math.max(1, (columnWidth / step).ceil()) * step
                : math.max(columnWidth, lineHeight);
          }
          cursor += spacing(margin?.bottom);
        }
      }
      arranged[cell] = pieces;
      final needed =
          math.max(step, cursor) +
          math.max(1, ((inset + (box?.insetLeft ?? 0)) / step).ceil()) * step;
      final across = cell.row + cell.rowSpan;
      final available = rowWidths
          .getRange(cell.row, across)
          .fold(0.0, (a, b) => a + b);
      if (needed > available + .001) {
        rowWidths[across - 1] += needed - available;
        tracks[across - 1] = (rowWidths[across - 1] / step - 1e-8).ceil();
      }
    }
    final baselineShift = _cellBaselineShifts(arranged, author, rowWidths);
    final rows = [0];
    final rowGap = author.crossGap;
    final extents = publicationRowExtents(
      display,
      styles,
      options,
      [for (final w in rowWidths) math.max(0.0, w - rowGap)],
      viewport.height,
      rowGap,
      author.cells,
    );
    // 断点仍在文字列之间。额外留白放在原行末尾，不用整列取整，也不生成纯留白续页。
    final axes = [0.0];
    for (final (i, count) in tracks.indexed) {
      final origin = axes.last;
      for (var j = 1; j < count; j++) {
        axes.add(origin + j * step);
      }
      final requested = extents[i] + rowGap;
      axes.add(
        origin +
            math.max(
              rowWidths[i],
              intact ? requested : math.min(viewport.width, requested),
            ),
      );
      rows.add(axes.length - 1);
    }
    final naturalWidth = axes.last;
    final zoom = intact
        ? math.min(
            1.0,
            math.min(
              viewport.width / naturalWidth,
              viewport.height / bands.last,
            ),
          )
        : 1.0;
    final pageWidth = intact ? naturalWidth : viewport.width;
    final pageHeight = bands.last;
    final shift = intact
        ? Offset(
            viewport.width - naturalWidth * zoom + finish,
            (fullHeight - pageHeight * zoom) / 2,
          )
        : Offset(finish, author.offset);
    Rect project(Rect rect) => zoom == 1
        ? rect.shift(shift)
        : (rect.topLeft * zoom + shift) & (rect.size * zoom);
    final breaks = styles == null || display.rows.length != table.rows
        ? null
        : tableBreakRules(display, styles, [
            for (final row in display.rows) styles[row.element.styleId ?? 0],
          ]);
    final headerRows = breaks?.headerRows ?? 0;
    final kept = breaks?.keptGroups ?? const <int, int>{};
    final headerTracks = rows[headerRows];
    final forcedRows = visible
        .where(
          (cell) =>
              cell.blocks.any((id) => tree.pageBreaks[id]?.isNotEmpty == true),
        )
        .map((c) => rows[c.row])
        .toSet();
    for (final row in breaks?.forcedRows ?? const <int>{}) {
      forcedRows.add(rows[row]);
    }
    // 提前记录被跨行格占用的行界，避免每页反复遍历整表寻找断点。
    final crossed = <int>{};
    final buckets = List.generate(table.rows, (_) => <ContentTableCell>[]);
    for (final c in visible) {
      for (var i = c.row; i < c.row + c.rowSpan; i++) {
        if (i != c.row) crossed.add(rows[i]);
        buckets[i].add(c);
      }
    }
    var rowStart = 0;
    var from = 0;
    while (from < rows.last) {
      final repeatHeader =
          from >= headerTracks &&
          headerTracks > 0 &&
          options.settings.pageTurnEffect.name != 'scroll' &&
          axes[headerTracks] <= viewport.width / 4 + .001;
      final reserved = repeatHeader ? headerTracks : 0;
      var room = pageWidth - axes[reserved];
      // 首段可以接在正文后。首个不可拆分的行组放不下时让调用方换页，
      // 后续每页都从整页宽度扣除重复表头，沿用同一份格子测量。
      if (!intact && firstBand == 0 && from == 0 && firstWidth != null) {
        final free = firstWidth - start - finish;
        var group = 1;
        while (group < table.rows &&
            (crossed.contains(rows[group]) ||
                (kept[0] ?? 0) > group ||
                group <= headerRows) &&
            !forcedRows.contains(rows[group])) {
          group++;
        }
        final needed = axes[rows[group]];
        // 首组必须和题一起换页时，新页仍需扣除表题占用的宽度。
        final available = needed <= free + .001
            ? free
            : pageWidth - captionWidth;
        if (needed <= available + .001) room = math.min(room, available);
      }
      var pageLimit = intact ? rows.last : from + 1;
      while (pageLimit < rows.last &&
          axes[pageLimit + 1] - axes[from] <= room + .001) {
        pageLimit++;
      }
      // 能在完整原行或跨行合并组后断开时，不切开单元格。
      final limit = forcedRows
          .where((edge) => edge > from)
          .fold<int>(pageLimit, math.min);
      while (rowStart + 1 < rows.length && rows[rowStart + 1] <= from) {
        rowStart++;
      }
      final natural = rows
          .skip(rowStart + 1)
          .takeWhile((edge) => edge <= limit)
          .where(
            (edge) =>
                edge > from &&
                edge <= limit &&
                (forcedRows.contains(edge) ||
                    !kept.entries.any((g) {
                      final start = rows[g.key], end = rows[g.value];
                      return start >= from &&
                          start < edge &&
                          end > edge &&
                          axes[end] - axes[start] <= room + .001;
                    })) &&
                !crossed.contains(edge),
          )
          .lastOrNull;
      final to = natural ?? limit;
      final cells = <VerticalTableCellBox>[];
      final frames = <VerticalFrame>[];
      final lines = <(Rect, int), VerticalFrame>{};
      final pieces = <VerticalPiece>[];
      final repeated = <VerticalPiece>[];
      void add(int start, int end, int offset, bool isRepeat) {
        final right = pageWidth - axes[offset];
        final bounds = Rect.fromLTRB(
          right - (axes[end] - axes[start]),
          0,
          right,
          pageHeight,
        );
        backdrops.paint(
          frames,
          rows,
          axes,
          isRepeat ? 0 : rowStart,
          start,
          end,
          bounds,
          project,
          author.crossGap,
        );
        final bandCells = <ContentTableCell>{};
        for (
          var r = isRepeat ? 0 : rowStart;
          r < table.rows && rows[r] < end;
          r++
        ) {
          bandCells.addAll(buckets[r]);
        }
        for (final cell in bandCells) {
          final leftTrack = math.max(start, rows[cell.row]);
          final rightTrack = math.min(end, rows[cell.row + cell.rowSpan]);
          if (leftTrack >= rightTrack) continue;
          final top = startOf(cell), bottom = endOf(cell);
          final hidden =
              !author.collapse &&
              styles?[display.cells[cell]?.element.styleId ?? 0]
                      .table
                      .emptyCells ==
                  'hide' &&
              !media.containsKey(cell) &&
              text[cell]!.every(
                (b) => b.units.every((u) => u.text.trim().isEmpty),
              );
          cells.add((
            row: cell.row,
            column: cell.column,
            header: cell.header,
            rect: project(
              Rect.fromLTRB(
                right - (axes[rightTrack] - axes[start]) + author.crossGap / 2,
                top,
                right - (axes[leftTrack] - axes[start]) - author.crossGap / 2,
                bottom,
              ),
            ).intersect(Offset.zero & Size(fullWidth, fullHeight)),
            background: hidden ? null : fill[cell],
            styled: hidden || author.enabled,
          ));
          if (hidden) continue;
          final rect = cells.last.rect;
          final box = author.cells[cell];
          if (box != null) {
            frames.add(_frame(rect, box, edges: !author.collapse));
          }
          // 旋转后先裁出当前页的线段，公共边只绘制一次。
          for (final (side, a, b, border)
              in author.edges[cell] ??
                  const <(int, int, int, CollapsedBorder)>[]) {
            if (side == 0 && leftTrack != rows[cell.row] ||
                side == 2 && rightTrack != rows[cell.row + cell.rowSpan]) {
              continue;
            }
            final turn = (side + 1) % 4;
            final clip = side.isEven
                ? Rect.fromLTRB(
                    bounds.left,
                    bands[(a - bandOrigin).clamp(0, bands.length - 1)],
                    bounds.right,
                    bands[(b - bandOrigin).clamp(0, bands.length - 1)],
                  )
                : Rect.fromLTRB(
                    right - (axes[rows[b]] - axes[start]),
                    top,
                    right - (axes[rows[a]] - axes[start]),
                    bottom,
                  );
            final part = rect.intersect(project(clip));
            if (part.isEmpty) continue;
            final key = turn.isEven
                ? Rect.fromLTRB(
                    part.left,
                    turn == 0 ? part.top : part.bottom,
                    part.right,
                    turn == 0 ? part.top : part.bottom,
                  )
                : Rect.fromLTRB(
                    turn == 1 ? part.right : part.left,
                    part.top,
                    turn == 1 ? part.right : part.left,
                    part.bottom,
                  );
            lines[(key, turn % 2)] = _frame(part, _edgeBox(turn, border, zoom));
          }
          var delta = right - (axes[rows[cell.row]] - axes[start]);
          delta -= baselineShift[cell] ?? 0;
          final alignment = author.across[cell];
          if ((alignment == 'middle' || alignment == 'bottom') &&
              arranged[cell]!.isNotEmpty) {
            final minX = arranged[cell]!
                .map((p) => p.rect.left)
                .reduce(math.min);
            final space =
                axes[rows[cell.row + cell.rowSpan]] -
                axes[rows[cell.row]] +
                minX -
                (box?.insetLeft ?? 0);
            delta -= math.max(0.0, space) * (alignment == 'middle' ? 0.5 : 1);
          }
          for (final piece in arranged[cell]!) {
            final rect = piece.rect.translate(delta, 0);
            if (rect.center.dx >= bounds.left &&
                rect.center.dx < bounds.right) {
              (isRepeat ? repeated : pieces).add((
                blockId: piece.blockId,
                start: piece.start,
                end: piece.end,
                rect: project(rect),
                gapBefore: piece.gapBefore * zoom,
                ink: zoom == 1 || piece.ink is VerticalMediaInk
                    ? piece.ink
                    : VerticalScaledInk(piece.ink, zoom),
              ));
            }
          }
        }
      }

      if (repeatHeader) add(0, headerTracks, 0, true);
      add(from, to, reserved, false);
      final body = project(
        Rect.fromLTWH(
          pageWidth - axes[reserved] - axes[to] + axes[from],
          0,
          axes[reserved] + axes[to] - axes[from],
          pageHeight,
        ),
      );
      final frame = Rect.fromLTRB(
        math.max(0, body.left - far),
        math.max(0, body.top - (outer?.insetLeft ?? 0)),
        math.min(fullWidth, body.right + near),
        math.min(fullHeight, body.bottom + (outer?.insetRight ?? 0)),
      );
      if (outer != null && cells.isNotEmpty) {
        frames.insert(
          0,
          _frame(frame, rotateBookBox(outer), edges: !author.collapse),
        );
      }
      yield (
        bounds: Rect.fromLTRB(
          math.max(0, frame.left - author.after),
          frame.top,
          fullWidth,
          frame.bottom,
        ),
        frames: [...frames, ...lines.values],
        pieces: pieces,
        cells: cells,
        repeated: repeated,
        view: zoom < 1
            ? (
                preview: project(Offset.zero & Size(naturalWidth, pageHeight)),
                scale: zoom,
              )
            : null,
      );
      from = to;
    }
    firstBand = lastBand;
  }
}
