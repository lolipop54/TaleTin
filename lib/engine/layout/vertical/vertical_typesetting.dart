import 'dart:math' as math;
import 'dart:ui';

import 'package:characters/characters.dart';
import 'package:flutter/painting.dart' show TextStyle;
import 'package:vertical_native/vertical_native.dart';

import '../../../domain/models/display_source_index.dart';
import 'vertical_font.dart';
import '../book_language.dart';
import 'vertical_orientation.g.dart';
import 'vertical_page.dart';

typedef VerticalUnit = ({
  String text,
  String language,
  int start,
  int end,
  double advance,
  VerticalInk ink,
});
typedef _Cluster = ({
  String value,
  int start,
  int end,
  String mode,
  String language,
});

final _digit = RegExp(r'^[0-9]$');
final _numberPrefix = RegExp(r'[+\-−±$¥￥€£#＄＃＋－]');
final _numberSuffix = RegExp(r'[%％‰‱°℃℉]');
final _numberJoin = RegExp(r'[.,:，．：/／\-‐‑–—~～×∶]');
// 中文段中的全角百分号、温度单位、货币符号也可能属于同一串数字。
bool _numberSymbol(String text, int i, String char) {
  final before = i > 0 && _digit.hasMatch(text[i - 1]);
  final after = i + 1 < text.length && _digit.hasMatch(text[i + 1]);
  return before && _numberSuffix.hasMatch(char) ||
      after && _numberPrefix.hasMatch(char) ||
      before && after && _numberJoin.hasMatch(char);
}

/// 原书可能单独给首位或单位设色，此时保留多个笔画片段但不在中间断列。
bool joinsVerticalNumber(String left, String right) {
  if (left.isEmpty || right.isEmpty) return false;
  final a = left[left.length - 1], b = right[0];
  if (_digit.hasMatch(a)) {
    if (_digit.hasMatch(b) || _numberSuffix.hasMatch(b)) return true;
    if (_numberJoin.hasMatch(b) &&
        right.length > 1 &&
        _digit.hasMatch(right[1])) {
      return true;
    }
  }
  return _digit.hasMatch(b) &&
      (_numberPrefix.hasMatch(a) || _numberJoin.hasMatch(a));
}

List<VerticalUnit> verticalUnits(
  String text,
  TextStyle style,
  VerticalFont? font,
  List<DisplayElement> elements,
  int blockIndex, {
  int sourceOffset = 0,
  String? paragraph,
  double? codeHeight,
  String? defaultLanguage,
}) {
  final hints = [
    for (final element in elements)
      if (element.textCombine != null ||
          element.textOrientation != null ||
          element.language != null ||
          element.ownWritingMode)
        for (final range in element.ranges)
          if (range.block == blockIndex) (element: element, range: range),
  ];
  final locales = <String, String>{};
  String languageOf(String? raw) => locales.putIfAbsent(raw ?? '', () {
    final locale = bookLocale(raw);
    if (locale == null || locale.languageCode == 'und') {
      return defaultLanguage ?? 'zh-CN';
    }
    return locale.toLanguageTag();
  });
  final size = style.fontSize!;
  // 没有局部方向变化的整段直立字直接交给 HarfBuzz，仍用原来的语言和字簇索引。
  // 数字、换行、混排和单独指定方向的跨度继续走下方的字素分组。
  if (font != null &&
      hints.isEmpty &&
      text.isNotEmpty &&
      text.runes.every((c) => c != 10 && !uax50Sideways(c)) &&
      (paragraph == null ||
          text.length == paragraph.length ||
          !_numberSuffix.hasMatch(text) &&
              !_numberPrefix.hasMatch(text) &&
              !_numberJoin.hasMatch(text))) {
    final units = <VerticalUnit>[];
    _shape(units, text, sourceOffset, style, font, languageOf(null));
    return units;
  }
  final clusters = <_Cluster>[];
  var offset = sourceOffset;
  for (final value in text.characters) {
    DisplayElement? hint;
    for (final entry in hints) {
      if (offset >= entry.range.start && offset < entry.range.end) {
        hint = entry.element;
      }
    }
    final mode = value == '\n'
        ? 'break'
        : hint?.textCombine == 'all'
        ? 'combine-${hint!.id}'
        : hint != null &&
              hint.ownWritingMode &&
              hint.writingMode == 'horizontal-tb' &&
              !hint.isContainer
        ? 'combine-${hint.id}'
        : switch (hint?.textOrientation) {
            'upright' => 'upright',
            'sideways' => 'sideways',
            _ =>
              _quotes.contains(value)
                  ? 'upright'
                  : uax50Sideways(value.runes.first) ||
                        _numberSymbol(
                          paragraph ?? text,
                          paragraph == null ? offset - sourceOffset : offset,
                          value,
                        )
                  ? 'sideways'
                  : 'upright',
          };
    final end = offset + value.length;
    clusters.add((
      value: value,
      start: offset,
      end: end,
      mode: mode,
      language: languageOf(hint?.language),
    ));
    offset = end;
  }

  final result = <VerticalUnit>[];
  var i = 0;
  while (i < clusters.length) {
    final first = clusters[i];
    var end = i + 1;
    // 仅保留原书明确指定的合排范围。短数字与其他数字一样按字串侧排。
    final mode = first.mode;
    if (mode != 'break') {
      // 预格式文本中的长路径、哈希、无空格代码也要能折列。按字素切成
      // 版心放得下的短段，避免把几百个字符整体压缩到一列。
      final maxCount = codeHeight != null && mode == 'sideways'
          ? math.max(1, (codeHeight / size).floor())
          : clusters.length;
      while (end < clusters.length &&
          end - i < maxCount &&
          clusters[end].mode == mode &&
          clusters[end].language == first.language &&
          (mode != 'sideways' ||
              first.value.trim().isNotEmpty &&
                  clusters[end].value.trim().isNotEmpty)) {
        end++;
      }
    }
    final stop = clusters[end - 1].end;
    final value = text.substring(
      first.start - sourceOffset,
      stop - sourceOffset,
    );
    if (mode == 'upright') {
      _shape(result, value, first.start, style, font, first.language);
    } else {
      final ink = VerticalTextInk(value, style, sideways: mode == 'sideways');
      result.add((
        text: value,
        language: first.language,
        start: first.start,
        end: stop,
        advance: mode == 'sideways' ? math.max(ink.width, 0.0) : size,
        ink: ink,
      ));
    }
    i = end;
  }
  return result;
}

// Tr 夹注优先采用字体本身的竖排替代字形。只有横向字形时旋转一次。
const _quotes = '“”‘’';
const _turnPairs = '《》〈〉（）〔〕【】〖〗〘〙〚〛［］｛｝「」『』﹙﹚﹛﹜﹝﹞';
VerticalTextInk _fallbackText(String value, TextStyle style, String language) {
  const corner = {'“': '﹃', '”': '﹄', '‘': '﹁', '’': '﹂'};
  final local = language.startsWith('zh') ? corner[value] : null;
  return VerticalTextInk(
    local ?? value,
    style,
    sideways:
        local == null &&
        (_turnPairs.contains(value) || corner.containsKey(value)),
  );
}

void _shape(
  List<VerticalUnit> units,
  String text,
  int start,
  TextStyle style,
  VerticalFont? font,
  String language,
) {
  final size = style.fontSize!;
  final shaped = font?.native.shape(text, language) ?? const <VerticalGlyph>[];
  if (font == null || shaped.isEmpty) {
    var offset = start;
    for (final value in text.characters) {
      units.add((
        text: value,
        language: language,
        start: offset,
        end: offset + value.length,
        advance: size,
        ink: _fallbackText(value, style, language),
      ));
      offset += value.length;
    }
    return;
  }
  final scale = size / font.native.unitsPerEm;
  for (var i = 0; i < shaped.length;) {
    final cluster = shaped[i].cluster;
    var next = i + 1;
    while (next < shaped.length && shaped[next].cluster == cluster) {
      next++;
    }
    final end = next == shaped.length ? text.length : shaped[next].cluster;
    final value = text.substring(cluster, end);
    final single = next == i + 1 && shaped[i].id != 0;
    // 西文引号的横排轮廓也可能命中字体缓存。先应用语言对应的竖排形式，
    // 保留原文和 UTF-16 范围，中文使用直角引号，其他语言转向一次。
    if (value.length == 1 && _quotes.contains(value)) {
      units.add((
        text: value,
        language: language,
        start: start + cluster,
        end: start + end,
        advance: size,
        ink: _fallbackText(value, style, language),
      ));
      i = next;
      continue;
    }
    final punctuation = single && '、。，．；：！？'.contains(value);
    final key = single
        ? font.inkKey(shaped[i], size, punctuation ? '$language/$value' : '')
        : null;
    if (key != null) {
      final cached = font.cachedInk(key);
      if (cached != null) {
        units.add((
          text: value,
          language: language,
          start: start + cluster,
          end: start + end,
          advance: math.max(0.0, -shaped[i].advanceY * scale),
          ink: cached,
        ));
        i = next;
        continue;
      }
    }
    var penX = 0.0, penY = 0.0;
    var missing = false;
    final paths = <({Path outline, double x, double y})>[];
    for (var g = i; g < next; g++) {
      final glyph = shaped[g];
      if (glyph.id == 0) {
        missing = true;
        break;
      }
      paths.add((
        outline: font.outline(glyph.id),
        x: penX + glyph.offsetX,
        y: penY + glyph.offsetY,
      ));
      penX += glyph.advanceX;
      penY += glyph.advanceY;
    }
    if (missing) {
      final backup = font.fallbackFor(value, language);
      if (backup != null) {
        _shape(units, value, start + cluster, style, backup, language);
        i = next;
        continue;
      }
    }
    if (single && _turnPairs.contains(value)) {
      final bounds = paths.single.outline.getBounds();
      if (bounds.height > bounds.width * 1.15) {
        units.add((
          text: value,
          language: language,
          start: start + cluster,
          end: start + end,
          advance: size,
          ink: _fallbackText(value, style, language),
        ));
        i = next;
        continue;
      }
    }
    // 字体可能为所有地区返回同一枚竖排标点。按实际墨迹定位，保留原推进量。
    if (punctuation) {
      final locale = bookLocale(language);
      final centered =
          locale?.languageCode == 'zh' &&
          (locale?.countryCode == 'TW' ||
              locale?.countryCode == 'HK' ||
              locale?.countryCode == 'MO' ||
              locale?.countryCode == null && locale?.scriptCode == 'Hant');
      final corner =
          !centered &&
          (locale?.languageCode == 'zh' || locale?.languageCode == 'ja') &&
          '、。，．'.contains(value);
      if (centered || corner) {
        final path = paths.single.outline;
        final bounds = path.getBounds();
        final em = font.native.unitsPerEm.toDouble();
        final dx = corner
            ? math.max(0.0, math.min(.28 * em, .46 * em - bounds.width / 2))
            : 0.0;
        final dy = corner
            ? math.max(.22 * em, bounds.height / 2 + .04 * em)
            : -penY * .5;
        paths[0] = (
          outline: path,
          x: dx - bounds.center.dx,
          y: -dy - bounds.center.dy,
        );
      }
    }
    units.add((
      text: value,
      language: language,
      start: start + cluster,
      end: start + end,
      advance: missing ? size : math.max(0, -penY * scale),
      ink: missing
          ? _fallbackText(value, style, language)
          : key == null
          ? VerticalOutlineInk(paths, scale)
          : font.rememberInk(key, VerticalOutlineInk(paths, scale)),
    ));
    i = next;
  }
}
