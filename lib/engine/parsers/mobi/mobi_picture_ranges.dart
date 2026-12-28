import 'dart:convert';
import 'dart:typed_data';

/// 老式漫画可能把整卷图片引用放进一个很短的 HTML 文件。
/// 只扫描标记，Latin-1 一字节对应一个下标，中文和 UTF-8 字节偏移不会错位。
/// 带正文、复杂表格或 SVG 组合的出版物保持原有逻辑单元。
List<int> mobiPictureRanges(Uint8List bytes) {
  final tags = latin1.decode(bytes);
  final images = RegExp(
    r'<img\b[^>]*>',
    caseSensitive: false,
  ).allMatches(tags).toList();
  if (images.length < 2 ||
      RegExp(
        r'<(?:table|svg|math|pre|script)\b',
        caseSensitive: false,
      ).hasMatch(tags)) {
    return const [];
  }
  final breaks = RegExp(r'<mbp:pagebreak\b[^>]*>', caseSensitive: false);
  final result = <int>[0];
  final markup = RegExp(r'<[^>]*>|&nbsp;|&#160;|\s+', caseSensitive: false);
  for (var i = 1; i < images.length; i++) {
    final last = images[i - 1].end;
    final gap = tags.substring(last, images[i].start);
    final page = breaks.firstMatch(gap);
    // 只在明确分页或纯图片的块之间分开。同一行的小图标不能拆页。
    if (page != null) {
      result.add(last + page.start);
    } else if (gap.replaceAll(markup, '').isEmpty &&
        (images.length >= 6 ||
            RegExp(
              r'<(?:p|div|br|center)\b',
              caseSensitive: false,
            ).hasMatch(gap))) {
      final element = RegExp(
        r'<(?:p|div|center)\b',
        caseSensitive: false,
      ).allMatches(gap).lastOrNull;
      result.add(element == null ? images[i].start : last + element.start);
    } else {
      return const [];
    }
  }
  final visible = tags
      .replaceAll(
        RegExp(r'<head\b[^>]*>[\s\S]*?</head>', caseSensitive: false),
        '',
      )
      .replaceAll(markup, '');
  if (visible.isNotEmpty && !breaks.hasMatch(tags)) return const [];
  return result;
}
