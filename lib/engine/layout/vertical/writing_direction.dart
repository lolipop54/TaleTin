import '../../../domain/models/book.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/display_source_index.dart';
import '../../../domain/models/reading_settings.dart';

// 固定图片使用原始图像排版，但阅读方向跟随同一个全局开关。
bool readsRightToLeft(
  BookFormat? format,
  ChapterContent? content,
  ReadingSettings settings,
) {
  if (settings.layoutMode.isOriginal ||
      (format != BookFormat.txt && format?.usesOriginalWebView != true)) {
    return false;
  }
  return settings.writingMode == ReaderWritingMode.vertical ||
      usesVerticalWriting(format, content, settings);
}

bool usesVerticalWriting(
  BookFormat? format,
  ChapterContent? content,
  ReadingSettings settings,
) {
  if (settings.layoutMode.isOriginal ||
      (format != BookFormat.txt && format?.usesOriginalWebView != true) ||
      content?.isFixedImagePage == true) {
    return false;
  }
  switch (settings.writingMode) {
    case ReaderWritingMode.horizontal:
      return false;
    case ReaderWritingMode.vertical:
      return true;
    case ReaderWritingMode.book:
      return format?.usesOriginalWebView == true &&
          content != null &&
          hasVerticalBody(content);
  }
}

// 滚动进度和键鼠状态都会重建阅读区。同一份不可变正文只解析一次方向，
// 切章后这份缓存随正文释放，手动指定的横竖方向仍然优先。
final _bodyDirections = Expando<bool>();

bool hasVerticalBody(ChapterContent content) => _bodyDirections[content] ??=
    content.displaySourceJson?['openingVertical'] == true ||
    declaredVerticalBody(content) == true;

// 保留“作者没写方向”和“作者指定横排”的区别。只有前者允许用包里的提示。
bool? declaredVerticalBody(ChapterContent content) {
  bool? direction(String? mode) => switch (mode) {
    'vertical-rl' || 'vertical-lr' => true,
    'horizontal-tb' => false,
    _ => null,
  };
  final elements = content.displaySourceJson?['elements'] as List?;
  if (elements == null || !elements.any((e) => e is Map && e['wm'] != null)) {
    return null;
  }
  final source = DisplaySourceIndex.fromJson(content.displaySourceJson);
  if (source == null) return null;
  // 章标题和正文中的局部竖排不会改变整章方向。
  for (var i = 0; i < content.blocks.length; i++) {
    final block = content.blocks[i];
    if (block.kind != BlockKind.paragraph || block.runLength == 0) continue;
    final mode = direction(source.ownerOfBlock(i)?.writingMode);
    if (mode != null) return mode;
    break;
  }
  for (final element in source.elements.reversed) {
    if (element.tag != 'body' && element.tag != 'html') continue;
    final mode = direction(element.writingMode);
    if (mode != null) return mode;
  }
  return null;
}
