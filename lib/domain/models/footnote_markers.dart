// 中文数字只接受成对的龟甲括号，避免把单独的「一」或章名当成注号。
// 书中既有「十一」也有逐位书写的「一一」，保留原编号用于往返核对。
final _chineseNumeralPrefix = RegExp(r'^〔\s*([〇零一二三四五六七八九十百千]{1,6})\s*〕');

/// 注释编号的文字身份。普通数字去掉外层括号。
/// 此处不负责把普通数字链接判为脚注，链接身份仍由来源与上下文决定。
String? noteMarkerKey(String text, {bool allowChineseNumerals = true}) {
  var value = text.trim();
  if (allowChineseNumerals && value.startsWith('〔')) {
    final match = _chineseNumeralPrefix.firstMatch(value);
    if (match != null && match.end == value.length) return '〔${match[1]}〕';
  }
  const pairs = {'[': ']', '(': ')', '（': '）', '【': '】', '〔': '〕'};
  while (value.length >= 2 && pairs[value[0]] == value[value.length - 1]) {
    value = value.substring(1, value.length - 1).trim();
  }
  const superscripts = '⁰¹²³⁴⁵⁶⁷⁸⁹';
  // 圈码是编号本身，保留数字身份，兼容正文圈码与注释普通数字的往返。
  const circled = [
    '①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳',
    '㉑㉒㉓㉔㉕㉖㉗㉘㉙㉚㉛㉜㉝㉞㉟',
    '㊱㊲㊳㊴㊵㊶㊷㊸㊹㊺㊻㊼㊽㊾㊿',
    '❶❷❸❹❺❻❼❽❾❿',
    '➀➁➂➃➄➅➆➇➈➉',
    '⓵⓶⓷⓸⓹⓺⓻⓼⓽⓾',
  ];
  for (var i = 0; i < circled.length; i++) {
    final at = circled[i].indexOf(value);
    if (value.length == 1 && at >= 0) {
      return '${at + (i == 1
              ? 21
              : i == 2
              ? 36
              : 1)}';
    }
  }
  value = value.split('').map((c) {
    final index = superscripts.indexOf(c);
    return index < 0 ? c : '$index';
  }).join();
  return RegExp(
        r'^(?:\d{1,4}|注(?:[a-z]{1,3}|\d{1,4}))$',
        caseSensitive: false,
      ).hasMatch(value)
      ? value.toLowerCase()
      : null;
}

/// 「注20」「〔一〕」这样的上标链接需要到注释段核对编号。
String? numberedChineseNoteKey(String text) {
  final marker = noteMarkerKey(text);
  return marker != null &&
          (marker.startsWith('〔') || _numberedChineseNote.hasMatch(marker))
      ? marker
      : null;
}

final _numberedChineseNote = RegExp(r'^注\d{1,4}$');

/// 独立空锚点后只接紧邻的编号注释，不能跳到下一段找一个看似合适的编号。
bool startsWithNoteMarker(String text) =>
    _chineseNumeralPrefix.hasMatch(text.trimLeft()) ||
    RegExp(
      r'^[\[（(【〔\s]*(?:[①-⑳㉑-㉟㊱-㊿❶-❿➀-➉⓵-⓾]|(?:\d{1,4}|[⁰¹²³⁴⁵⁶⁷⁸⁹]{1,4}|注(?:[a-z]{1,3}|\d{1,4}))(?:[\]）)】〕.、\s]|$))',
      caseSensitive: false,
    ).hasMatch(text.trimLeft());

bool onlyNoteOpeningBrackets(String text) =>
    RegExp(r'^[\[（(【〔\s]+$').hasMatch(text);

String stripLeadingBracketedNoteMarker(String text) {
  final chinese = _chineseNumeralPrefix.firstMatch(text);
  if (chinese != null) return text.substring(chinese.end).trimLeft();
  final prefix = RegExp(
    r'^[\[（(【〔]+\s*(?:\d{1,4}|[⁰¹²³⁴⁵⁶⁷⁸⁹]{1,4}|注(?:[a-z]{1,3}|\d{1,4}))\s*[\]）)】〕]+\s*',
    caseSensitive: false,
  ).firstMatch(text);
  return prefix != null && noteMarkerKey(prefix.group(0)!) != null
      ? text.substring(prefix.end)
      : text;
}
