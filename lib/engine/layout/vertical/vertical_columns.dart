import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../text_flow_rules.dart';
import 'vertical_line_break.dart';
import 'vertical_media.dart';
import 'vertical_code.dart';
import 'vertical_page.dart';
import 'vertical_wrapping.dart';
import 'vertical_typesetting.dart';

/// [start, end) 为本列原文，visibleEnd 之后的列尾空格只保留位置。
/// next 另跳过换行符。分页、绕图和表格使用相同的断列与绘制范围。
typedef VerticalColumnFit = ({
  int start,
  int visibleEnd,
  int end,
  int next,
  double spacing,
});

VerticalColumnFit fitVerticalColumn(
  List<VerticalUnit> units,
  List<String> texts,
  int start,
  double height, {
  bool justify = true,
  bool hyphenate = false,
  Set<int>? softBreaks,
}) {
  var end = start;
  var heightUsed = 0.0;
  while (end < units.length && units[end].text != '\n') {
    if (units[end].ink case VerticalMediaInk(block: true)) {
      if (end == start) {
        heightUsed += units[end++].advance;
      }
      break;
    }
    if (hyphenate &&
        heightUsed + units[end].advance > height + .001 &&
        splitVerticalWord(units, texts, end, height - heightUsed)) {
      heightUsed += units[end].advance;
      end++;
      break;
    }
    final advance = units[end].advance;
    if (end > start && heightUsed + advance > height + .001) break;
    heightUsed += advance;
    end++;
  }
  final naturalEnd = end;
  var visibleEnd = end;
  if (end < units.length && texts[end] != '\n') {
    if (!((softBreaks?.contains(units[end].start) ?? false) ||
        units[end].ink is VerticalMediaInk ||
        end > start && units[end - 1].ink is VerticalMediaInk)) {
      end = verticalColumnEnd(
        texts,
        start,
        end,
        languageAt: (i) => units[i].language,
      );
    }
    // 自动换列时，断点可能在一串普通空格中间，也可能恰好在它之前。
    // 空格随前列保留原文偏移，不挤占字高，也不让下一列出现多余的缩进。
    if (end < units.length &&
        end > start &&
        sameNoBreak(units[end - 1], units[end])) {
      var earlier = end;
      while (earlier > start && sameNoBreak(units[earlier - 1], units[end])) {
        earlier--;
      }
      if (earlier > start) end = earlier;
    }
    visibleEnd = end;
    while (visibleEnd > start && texts[visibleEnd - 1] == ' ') {
      visibleEnd--;
    }
    if (visibleEnd > start) {
      while (end < texts.length && texts[end] == ' ') {
        end++;
      }
    } else {
      // 保留整列空白和显式缩进，极窄版心也要继续推进。
      visibleEnd = end;
    }
  }
  final hardBreak = end < units.length && texts[end] == '\n';
  // 先按自然字距和标点禁则定好断点，再分配余量，不能让对齐改变分页。
  var spacing = 0.0;
  if (visibleEnd > start + 1 &&
      TextFlowRules.shouldSpace(
        justify: justify,
        hasMore: end < units.length,
        hardBreak: hardBreak,
      )) {
    for (var i = visibleEnd; i < naturalEnd; i++) {
      heightUsed -= units[i].advance;
    }
    final remaining = height - heightUsed;
    if (remaining > 0) {
      var gaps = 0;
      for (var i = start + 1; i < visibleEnd; i++) {
        if (!sameNoBreak(units[i - 1], units[i]) &&
            _canSpace(texts[i - 1], texts[i])) {
          gaps++;
        }
      }
      spacing = TextFlowRules.spacing(remaining, gaps.toDouble());
    }
  }
  final next = hardBreak ? end + 1 : math.max(start + 1, end);
  return (
    start: start,
    visibleEnd: visibleEnd,
    end: end,
    next: next,
    spacing: spacing,
  );
}

// 西文、合排数字、注音和图片已各自成组。成对的破折号和省略号也不能从中间拉开。
bool _canSpace(String left, String right) =>
    !joinsNonBreakingSpace(left, right) &&
    !joinsVerticalNumber(left, right) &&
    !(left.endsWith('—') && right.startsWith('—')) &&
    !(left.endsWith('…') && right.startsWith('…'));

Iterable<VerticalPiece> verticalColumnPieces(
  String blockId,
  List<VerticalUnit> units,
  Rect column, {
  required VerticalColumnFit fit,
}) sync* {
  var top = column.top;
  final spacing = fit.spacing;
  String? previous;
  for (var i = fit.start; i < fit.visibleEnd; i++) {
    final unit = units[i];
    // 仅移动字框，保持字形高度、图像比例和原文偏移。
    final gap =
        spacing > 0 &&
            previous != null &&
            !sameNoBreak(units[i - 1], units[i]) &&
            _canSpace(previous, unit.text)
        ? spacing
        : 0.0;
    top += gap;
    previous = unit.text;
    final height = math.min(unit.advance, math.max(0.0, column.bottom - top));
    yield (
      blockId: blockId,
      start: unit.start,
      end: unit.end,
      rect: Rect.fromLTWH(column.left, top, column.width, height),
      gapBefore: gap,
      ink: unit.ink,
    );
    top += height;
  }
  // 保留零高度的原文字框，页末定位仍能区分空格与下一页首字。
  final keepBreak =
      fit.next > fit.end &&
      fit.end < units.length &&
      units[fit.end].ink is VerticalCodeBreak &&
      units[fit.end].end > units[fit.end].start;
  final end = keepBreak ? fit.next : fit.end;
  for (var i = fit.visibleEnd; i < end; i++) {
    final unit = units[i];
    yield (
      blockId: blockId,
      start: unit.start,
      end: unit.end,
      rect: Rect.fromLTWH(column.left, top, column.width, 0),
      gapBefore: 0.0,
      ink: unit.ink,
    );
  }
}

double verticalFirstIndent(
  double value,
  double top,
  double bottom,
  double size, {
  required bool inset,
}) => value.clamp(
  inset ? 0.0 : -math.max(0.0, top),
  math.max(0.0, bottom - top - size),
);
