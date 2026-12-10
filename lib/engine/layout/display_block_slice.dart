import 'dart:math' as math;

import '../../domain/models/book_document.dart';

/// 测量同一个原文块的一段文字时，把显示范围换算到这段的起点。
ContentBlock sliceDisplayBlock(ContentBlock block, int from, int to) {
  var offset = 0;
  final runs = <TextRun>[];
  for (final run in block.runs) {
    if (offset >= to) break;
    final end = offset + run.text.length;
    if (end > from) {
      runs.add(
        from <= offset && end <= to
            ? run
            : TextRun(
                run.text.substring(
                  math.max(0, from - offset),
                  math.min(run.text.length, to - offset),
                ),
                bold: run.bold,
                italic: run.italic,
                superscript: run.superscript,
                subscript: run.subscript,
                color: run.color,
                sizeScale: run.sizeScale,
                underline: run.underline,
                strike: run.strike,
                link: run.link,
                footnote: run.footnote,
                styleId: run.styleId,
              ),
      );
    }
    offset = end;
  }
  return ContentBlock(
    id: block.id,
    kind: block.kind,
    level: block.level,
    runs: runs,
    styleId: block.styleId,
    nest: block.nest,
    ordered: block.ordered,
    ordinal: block.ordinal,
    isQuoteContainer: block.isQuoteContainer,
    boxId: block.boxId,
    parentBox: block.parentBox,
    breaks: [
      for (final position in block.breaks)
        if (position >= from && position < to) position - from,
    ],
    inlineImages: [
      for (final image in block.inlineImages)
        if (image.offset >= from &&
            (image.offset < to || to == block.runLength))
          image.positioned(image.offset - from),
    ],
    inlineBoxes: [
      for (final span in block.inlineBoxes)
        if (span.start < to && span.end > from)
          InlineBoxSpan(
            start: math.max(span.start, from) - from,
            end: math.min(span.end, to) - from,
            id: span.id,
            box: span.box,
            scale: span.scale,
            styleId: span.styleId,
            first: span.first && span.start >= from,
            last: span.last && span.end <= to,
          ),
    ],
  );
}
