import '../../../domain/models/book_document.dart';
import '../../layout/vertical/writing_direction.dart';
import 'epub_archive.dart';
import 'epub_package.dart';
import 'xhtml_blocks.dart';

/// 只有开头连续的封面、扉页可以借用正文方向。正文、目录及后面的横排章
/// 都按本章声明处理，不能因为装订方向是 rtl 就把横排书变成竖排。
const openingProbeLimit = 6;
const openingProbeBytes = 512 * 1024;
const _maxTitleLength = 256;

bool openingCandidate(int ordinal, int length) =>
    ordinal < openingProbeLimit && length <= _maxTitleLength;

final _titlePage = RegExp(
  r'(^|/)(cover([_-]?page)?|title([_-]?page)?|frontispiece|扉|書名頁|书名页|封面)\.x?html?$',
  caseSensitive: false,
);

bool probeOpeningDirection(EpubPackage package) =>
    !package.fixedLayout && (package.spineRtl || package.primaryVertical);

bool openingPage(String path, List<ContentBlock> blocks, int length) =>
    (_titlePage.hasMatch(path) && length <= _maxTitleLength) ||
    blocks.isEmpty ||
    (blocks.length == 1 && blocks.single.kind == BlockKind.image);

/// 同步归档和异步条目在不同时间交付 CSS，但逐页停止条件和判定顺序一致。
class OpeningDirectionProbe {
  OpeningDirectionProbe(this._fallback);
  final bool _fallback;
  var _leading = 0;
  bool? _vertical;
  int get count => (_vertical ?? _fallback) ? _leading : 0;

  bool needsNext(int index, String path, XhtmlBlocks parsed) {
    if (openingPage(path, parsed.blocks, parsed.textLength)) {
      if (index == _leading) _leading++;
      return true;
    }
    if (_leading > 0) {
      // OPF 中的 primary-writing-mode 可与正文冲突，优先采用实读正文。
      _vertical = declaredVerticalBody(
        ChapterContent(
          chapterId: path,
          blocks: parsed.blocks,
          displaySourceJson: parsed.displaySourceJson,
        ),
      );
    }
    return false;
  }
}

XhtmlBlockBuilder openingPageBuilder(
  String path,
  String? Function(String) css, {
  bool Function(String)? containsResource,
}) => XhtmlBlockBuilder(
  basePath: path,
  buildTextMap: false,
  styleTextResolver: css,
  containsResource: containsResource,
  resolveImage: (entry) =>
      ResolvedImage(resourcePath: 'res/$entry', width: -1, height: -1),
);

int verticalOpeningCount(EpubArchive archive, EpubPackage package) {
  if (!probeOpeningDirection(package)) return 0;
  final probe = OpeningDirectionProbe(package.primaryVertical);
  var budget = openingProbeBytes;
  final sheets = <String, String?>{};
  String? css(String path) => sheets.putIfAbsent(path, () {
    final size = archive.find(path)?.size;
    if (size == null || size > budget) return null;
    budget -= size;
    return archive.readText(path);
  });
  try {
    // 只看开头少量文档，复用正式的 CSS 级联，不加载图片、字体或后续章节。
    for (final (index, item) in package.spine.take(openingProbeLimit).indexed) {
      if (item.isNav) continue;
      if (!item.isXhtml) break;
      final path = item.entryPath;
      final size = archive.find(path)?.size;
      if (size == null || size > budget) break;
      budget -= size;
      final parsed = openingPageBuilder(
        path,
        css,
        containsResource: archive.contains,
      ).convertBytes(archive.readBytes(path));
      if (!probe.needsNext(index, path, parsed)) break;
    }
  } on Object {
    // 可选的方向探测不阻塞正常读章，正式转换仍会报告源文件错误。
  }
  return probe.count;
}

/// 历史缓存缺少起始页方向。只补查开头的短页，不废弃整本书的正文缓存。
bool missingOpeningDirection(Chapter chapter, ChapterContent content) =>
    openingCandidate(chapter.ordinal, chapter.textLength) &&
    content.displaySourceJson?['openingVertical'] == null;
