import 'package:flutter/painting.dart';

import '../english_hyphenation.dart';
import 'vertical_annotations.dart';
import 'vertical_page.dart';
import 'vertical_typesetting.dart';

/// 一个不可拆段仍保留每个原文字符的矩形，选择和搜索不写入额外字符。
class VerticalNoBreak extends VerticalInk {
  const VerticalNoBreak(this.inner, this.group, this.ratio);
  final VerticalInk inner;
  final Object group;
  final double ratio;
  @override
  double get em => inner.em;
  @override
  double get sideSpace => inner.sideSpace;
  @override
  Color? get foreground => inner.foreground;
  @override
  bool get link => inner.link;
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    if (ratio == 1) {
      inner.paint(canvas, cell, brush);
      return;
    }
    canvas.save();
    canvas.translate(cell.center.dx, cell.top);
    canvas.scale(ratio);
    inner.paint(
      canvas,
      Rect.fromLTWH(-cell.width / 2, 0, cell.width, cell.height / ratio),
      brush,
    );
    canvas.restore();
  }
}

bool sameNoBreak(VerticalUnit a, VerticalUnit b) {
  final x = a.ink, y = b.ink;
  return x is VerticalNoBreak &&
      y is VerticalNoBreak &&
      identical(x.group, y.group);
}

void bindVerticalRun(List<VerticalUnit> list, int from, int to, double height) {
  final key = Object();
  final total = list.getRange(from, to).fold(0.0, (v, u) => v + u.advance);
  final ratio = total > height && height > 0 ? height / total : 1.0;
  for (var i = from; i < to; i++) {
    final u = list[i];
    list[i] = (
      start: u.start,
      end: u.end,
      text: u.text,
      language: u.language,
      advance: u.advance * ratio,
      ink: VerticalNoBreak(u.ink, key, ratio),
    );
  }
}

final _word = RegExp(r'^[A-Za-z\u00ad\u200b]{2,}$');

/// 只在行尾尝试断词，字典给的是插入软连字符后的下标。连字符仅参与绘制。
bool splitVerticalWord(
  List<VerticalUnit> units,
  List<String> texts,
  int at,
  double remaining,
) {
  if (remaining <= 0 || !_word.hasMatch(texts[at])) return false;
  final u = units[at], word = u.text;
  final wrap = u.ink;
  final ink = wrap is VerticalStyleInk ? wrap.inner : wrap;
  if (ink is! VerticalTextInk || !ink.sideways) return false;
  final clean = word.replaceAll(RegExp('[\\u00ad\\u200b]'), '');
  final points = EnglishHyphenation.display(clean).insertions;
  final cuts = <int, bool>{};
  if (clean.length != word.length) {
    for (var i = 1; i < word.length - 1; i++) {
      if (word[i] == '\u00ad' || word[i] == '\u200b') {
        cuts[i + 1] = word[i] == '\u00ad';
      }
    }
  } else {
    for (final (i, point) in points.indexed) {
      cuts[point - i] = true;
    }
  }
  if (cuts.isEmpty) return false;
  VerticalUnit make(int a, int b, bool dash) {
    final text = word.substring(a, b);
    final glyph = VerticalTextInk(
      text.replaceAll(RegExp('[\\u00ad\\u200b]'), '') + (dash ? '-' : ''),
      ink.style,
      sideways: true,
    );
    return (
      text: text,
      start: u.start + a,
      end: u.start + b,
      advance: glyph.width,
      language: u.language,
      ink: wrap is VerticalStyleInk
          ? VerticalStyleInk(
              glyph,
              size: wrap.size,
              bold: wrap.bold,
              italic: wrap.italic,
              strike: wrap.strike,
              foreground: wrap.foreground,
              link: wrap.link,
              shadows: wrap.shadows,
            )
          : glyph,
    );
  }

  final indexes = cuts.keys.toList();
  var lo = 0, hi = indexes.length;
  while (lo < hi) {
    final mid = (lo + hi) ~/ 2, cut = indexes[mid];
    if (make(0, cut, cuts[cut]!).advance <= remaining + .001) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo == 0) return false;
  final cut = indexes[lo - 1];
  final head = make(0, cut, cuts[cut]!), tail = make(cut, word.length, false);
  units[at] = head;
  units.insert(at + 1, tail);
  texts[at] = head.text;
  texts.insert(at + 1, tail.text);
  return true;
}
