part of 'block_measure.dart';

extension _CodeBlockMeasurement on BlockMeasurer {
  /// 每个源码行按自己的缩进量宽；额外保留包住代码框的引用容器。
  MeasuredBlock _measureCodeBlock({
    required ContentBlock block,
    required List<TextRun> runs,
    required List<TextStyle> styles,
    required String text,
    required double width,
    required double inset,
    required double markerInset,
    required BlockBox? box,
    required List<Shadow>? textShadow,
    required String? align,
    List<ContainerBoxFrame> containerBoxes = const [],
    double outerTop = 0,
    double outerBottom = 0,
    bool useParentBox = true,
    int sourceOffset = 0,
  }) {
    final parent = useParentBox ? block.parentBox : null;
    final outer = parent == null
        ? null
        : _boxFromRaw(
            ResolvedBlockStyle.of(
              ContentBlock(
                id: block.id,
                kind: block.kind,
                styleId: parent.styleId,
              ),
              table: styleTable,
            ).rawBox,
            options.settings.fontSize.toDouble(),
          );
    // 内框的内边距已在 width/inset 中；这里只再扣外层引用框的内边距。
    final inner = outer == null ? null : box;
    width -= (outer?.insetLeft ?? 0) + (outer?.insetRight ?? 0);
    inset += outer?.insetLeft ?? 0;
    final fontSize =
        styles.first.fontSize ?? options.settings.fontSize.toDouble();
    final style = _styleOf(block);
    final codeTop = outer == null
        ? 0.0
        : (inner?.insetTop ?? 0) + style.marginPixels(0, fontSize);
    final codeBottom = outer == null
        ? 0.0
        : (inner?.insetBottom ?? 0) + style.marginPixels(2, fontSize);
    final bodyTop = outer == null
        ? (box?.insetTop ?? 0) + outerTop
        : outer.insetTop + codeTop;
    final bodyBottom = outer == null
        ? (box?.insetBottom ?? 0) + outerBottom
        : outer.insetBottom + codeBottom;
    final spaceWidth = _spaceWidth(styles.first);
    final blockIndex = displayTree?.blockIndexById[block.id];
    final blanks = displayTree?.source?.codeBlanks[blockIndex];
    final indents = codeLineIndents(
      text,
      block.indents,
      displayTree?.source?.codeLines[blockIndex],
      sourceOffset: sourceOffset,
    );
    final starts = indents.keys.toList();
    final lines = <MeasuredLine>[];
    var total = 0.0;
    for (var li = 0; li < starts.length; li++) {
      final start = starts[li];
      final lastTextLine = li + 1 >= starts.length;
      // 本行文字范围（不含换行符）；换行符并进本行末尾，保证各行范围首尾相接
      final next = lastTextLine ? text.length : starts[li + 1];
      final hasNewline = next > start && text.codeUnitAt(next - 1) == 0x0A;
      final end = hasNewline ? next - 1 : next;
      if (end < start) continue;
      final left = codeIndentExtent(indents[start]! * spaceWidth, width);
      final available = width - left;
      final painter = TextPainter(
        text: TextSpan(
          children: BlockMeasurer._slice(runs, styles, start, end),
        ),
        textDirection: TextDirection.ltr,
        textScaler: options.textScaler,
      )..layout(maxWidth: available);
      final metrics = painter.computeLineMetrics();
      // 空行只占行高。把它放在下一行的原文起点，避免改变复制、书签和搜索位置。
      final emptyCount = blanks?[sourceOffset + start] ?? 0;
      if (emptyCount > 0 && metrics.isNotEmpty) {
        final blank = MeasuredLine(
          start: start,
          end: start,
          width: 0,
          height: metrics.first.height,
          hardBreak: true,
        );
        lines.addAll(List.filled(emptyCount, blank));
        total += blank.height * emptyCount;
      }
      var previousEnd = 0;
      for (var i = 0; i < metrics.length; i++) {
        final lineStart = i == 0
            ? 0
            : _lineStartAt(painter, metrics, i, previousEnd);
        final lineEnd = i == metrics.length - 1
            ? end - start
            : _lineStartAt(painter, metrics, i + 1, lineStart);
        lines.add(
          MeasuredLine(
            start: start + lineStart,
            end: (i == metrics.length - 1 && hasNewline)
                ? start + lineEnd + 1
                : start + lineEnd,
            height: metrics[i].height,
            width: metrics[i].width,
            hardBreak:
                metrics[i].hardBreak ||
                (i == metrics.length - 1 && !lastTextLine),
            left: left,
          ),
        );
        total += metrics[i].height;
        previousEnd = lineEnd;
      }
      painter.dispose();
    }
    return MeasuredBlock(
      blockId: block.id,
      kind: block.kind,
      level: block.level,
      text: text,
      runs: runs,
      runStyles: styles,
      lines: lines,
      height: total + bodyTop + bodyBottom,
      inset: inset,
      layoutWidth: width,
      displayPrefixLength: 0,
      align: align,
      marker: null,
      markerInset: markerInset,
      justify: false,
      hasScript: runs.any((run) => run.isScript),
      box: outer ?? box,
      boxId: outer == null ? block.boxId : parent!.id,
      containerBoxes: containerBoxes,
      boxIndent: inner?.insetLeft ?? 0,
      codeBox: inner,
      codeTop: codeTop,
      codeBottom: codeBottom,
      bodyTop: bodyTop,
      bodyBottom: bodyBottom,
      textStyle: BlockTextStyle(shadows: textShadow),
    );
  }
}

/// 横竖排共用源码行首和缩进。标签边界可能已经裁掉换行字符，
/// 这时用原书的显示索引恢复断点，原文偏移不变。
Map<int, int> codeLineIndents(
  String text,
  List<int> indents,
  Map<int, int>? sourceLines, {
  int sourceOffset = 0,
}) {
  final positions = <int>{0};
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 10) positions.add(i + 1);
  }
  for (final p in sourceLines?.keys ?? const <int>[]) {
    if (p >= sourceOffset && p < sourceOffset + text.length) {
      positions.add(p - sourceOffset);
    }
  }
  final ordered = positions.toList()..sort();
  return {
    for (final (i, start) in ordered.indexed)
      start:
          sourceLines?[start + sourceOffset] ??
          (i == 0 || i > indents.length ? 0 : indents[i - 1]),
  };
}

// 深缩进至多占一行（或一列）的四分之三。
double codeIndentExtent(double requested, double extent) =>
    math.min(requested, math.max(0.0, extent - extent * .25));
