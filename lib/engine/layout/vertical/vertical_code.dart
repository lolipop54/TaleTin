import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../../../domain/models/display_source_index.dart';
import '../block_measure.dart';
import '../layout_options.dart' show kCodeFontFamily;
import 'vertical_page.dart';
import 'vertical_typesetting.dart';

// Windows 的通用 monospace 会回退到比例字体。路径和用于补齐的
// 空格必须取同一套等宽度量，否则注释在多列之间会错开。
TextStyle verticalCodeStyle(TextStyle style) {
  if (defaultTargetPlatform != TargetPlatform.windows ||
      style.fontFamily != kCodeFontFamily) {
    return style;
  }
  return style.copyWith(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Courier New', ...?style.fontFamilyFallback],
  );
}

/// 页内跳过换行符。只有原文中真的占了一位的换行才会生成零高度的位置。
/// 标签边界或空行只推进一列，不向复制内容里插入空格。
class VerticalCodeBreak extends VerticalInk {
  const VerticalCodeBreak(this.indent);
  final double indent;

  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {}
}

double verticalCodeInset(List<VerticalUnit> units, int start, double height) {
  if (start == 0) return 0;
  final previous = units[start - 1].ink;
  if (previous is! VerticalCodeBreak) return 0;
  return math.min(
    codeIndentExtent(previous.indent, height),
    math.max(0.0, height - units[start].advance),
  );
}

List<VerticalUnit> verticalCodeUnits({
  required List<VerticalUnit> units,
  required String text,
  required ContentBlock block,
  required int index,
  required DisplaySourceIndex? source,
  required double space,
}) {
  final indents = codeLineIndents(
    text,
    block.indents,
    source?.codeLines[index],
  );
  final spaces = source?.codeSpaces[index];
  final blanks = source?.codeBlanks[index];
  final result = <VerticalUnit>[];
  void line(int from, int to) {
    final extra = blanks?[to] ?? 0;
    for (var i = 0; i <= extra; i++) {
      result.add((
        text: '\n',
        language: 'und',
        start: i == 0 ? from : to,
        end: to,
        advance: 0.0,
        ink: VerticalCodeBreak(i == extra ? (indents[to] ?? 0) * space : 0),
      ));
    }
  }

  for (final unit in units) {
    if (unit.start > 0 &&
        indents.containsKey(unit.start) &&
        result.lastOrNull?.text != '\n') {
      line(unit.start, unit.start);
    }
    if (unit.text == '\n') {
      line(unit.start, unit.end);
      continue;
    }
    final count = spaces?[unit.start] ?? 1;
    if (unit.text == ' ' && count > 1) {
      result.add((
        text: unit.text,
        language: unit.language,
        start: unit.start,
        end: unit.end,
        advance: count * space,
        ink: unit.ink,
      ));
    } else {
      result.add(unit);
    }
  }
  return result;
}
