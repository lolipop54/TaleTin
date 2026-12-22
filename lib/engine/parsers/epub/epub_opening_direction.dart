import '../../../domain/models/book_document.dart';
import '../../layout/vertical/writing_direction.dart';
import 'epub_archive.dart';
import 'epub_package.dart';
import 'xhtml_blocks.dart';

/// 只有开头连续的封面、扉页可以借用正文方向。正文、目录及后面的横排章
/// 都按本章声明处理，不能因为装订方向是 rtl 就把横排书变成竖排。
const _openingProbeLimit = 6;
const _maxTitleLength = 256;

bool openingCandidate(int ordinal, int length) =>
    ordinal < _openingProbeLimit && length <= _maxTitleLength;

final _titlePage = RegExp(
  r'(^|/)(cover([_-]?page)?|title([_-]?page)?|frontispiece|扉|書名頁|书名页|封面)\.x?html?$',
  caseSensitive: false,
);

int verticalOpeningCount(EpubArchive archive, EpubPackage package) {
  if (package.fixedLayout || !(package.spineRtl || package.primaryVertical)) {
    return 0;
  }
  var leading = 0;
  var budget = 512 * 1024;
  final sheets = <String, String?>{};
  String? css(String path) => sheets.putIfAbsent(path, () {
    final size = archive.find(path)?.size;
    if (size == null || size > budget) return null;
    budget -= size;
    return archive.readText(path);
  });
  try {
    // 只看开头少量文档，复用正式的 CSS 级联，不加载图片、字体或后续章节。
    for (final (index, item)
        in package.spine.take(_openingProbeLimit).indexed) {
      if (item.isNav) continue;
      final path = item.entryPath;
      final size = archive.find(path)?.size;
      if (size == null || size > budget) break;
      budget -= size;
      final parsed = XhtmlBlockBuilder(
        basePath: path,
        buildTextMap: false,
        styleTextResolver: css,
        containsResource: archive.contains,
        resolveImage: (entry) =>
            ResolvedImage(resourcePath: 'res/$entry', width: -1, height: -1),
      ).convertBytes(archive.readBytes(path));
      final title =
          _titlePage.hasMatch(path) && parsed.textLength <= _maxTitleLength;
      if (title || parsed.singleImagePath != null || parsed.blocks.isEmpty) {
        if (index == leading) leading++;
        continue;
      }
      if (leading == 0) return 0;
      final body = ChapterContent(
        chapterId: path,
        blocks: parsed.blocks,
        displaySourceJson: parsed.displaySourceJson,
      );
      // OPF 中的 primary-writing-mode 可与正文冲突，优先采用实读正文。
      final vertical = declaredVerticalBody(body);
      if (vertical != null) return vertical ? leading : 0;
      break;
    }
  } on Object {
    // 可选的方向探测不阻塞正常读章，正式转换仍会报告源文件错误。
  }
  return package.primaryVertical ? leading : 0;
}

/// 历史缓存缺少起始页方向。只补查开头的短页，不废弃整本书的正文缓存。
bool missingOpeningDirection(Chapter chapter, ChapterContent content) =>
    openingCandidate(chapter.ordinal, chapter.textLength) &&
    content.displaySourceJson?['openingVertical'] == null;
