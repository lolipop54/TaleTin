/// 章节正文与资源的读取契约（纯 Dart，不引用 Flutter / drift）。
///
/// 路径规则如下。
/// - 章节正文：`Chapter.contentPath` 相对**书籍目录** → `library/<bookId>/content/<版本>/<章>.json`
/// - 正文图片：`ContentBlock.resourcePath` 相对 **content/<版本>/** → `library/<bookId>/content/<版本>/res/...`
/// - 目录：`library/<bookId>/content/<版本>/manifest.json` 的嵌套 `toc`
library;

import 'dart:typed_data';

import '../services/content_session.dart';
export '../services/content_session.dart';
import '../models/book_document.dart';
import '../models/picture_reading.dart';
import '../models/locator.dart';
import '../models/book.dart';
import '../services/chapter_sections.dart';
import '../services/toc_entry_index.dart';
import '../services/txt_chapter_sections.dart';

typedef TocLocations = ({
  Map<String, Map<String, double?>> anchors,
  Map<String, Map<String, double>> headings,
});

typedef SpreadChapterStart = ({String blockId, int textOffset});
typedef PdfScanLoader = Future<(int, int, Uint8List)> Function(int width);
typedef PdfScanResolver = PdfScanLoader? Function(String resource);

/// 正文读取失败。
///
/// 只区分「文件不见了」与「内容读不出来」两类：前者是书被外部删除或导入不全，
/// 后者是文件损坏。界面据此给出不同文案与重试入口（设计文档 9.7）。
enum ContentErrorCode { missing, corrupted, sourceChanged }

class ContentFailure implements Exception {
  const ContentFailure(this.code, this.detail);

  final ContentErrorCode code;
  final String detail;

  String get message => switch (code) {
    ContentErrorCode.missing => '正文文件缺失，请重新导入这本书',
    ContentErrorCode.corrupted => '正文文件损坏，无法打开这一章',
    ContentErrorCode.sourceChanged => '源文件已改变',
  };

  @override
  String toString() => 'ContentFailure(${code.name}: $detail)';
}

extension ContentAccess on ChapterContentRepository {
  ContentSession? session(String id) {
    final access = this;
    return access is ContentSessions
        ? (access as ContentSessions).active(id)
        : null;
  }

  /// 返回实际正文中的段落和段内位置。null 表示旧书没有位置表，仍可用原文解析。
  Future<Map<String, BodyAnchor>?> chapterAnchors(
    String bookId,
    Chapter chapter,
    Set<String> fragments,
  ) async {
    final active = session(bookId);
    if (active != null) {
      return active.positionsFor(chapter, fragment: fragments.singleOrNull);
    }
    return indexedAnchors(bookId, chapter, fragments);
  }

  Future<ContentLease?> acquireBook(Book book) async {
    final access = this;
    return access is ContentSessions
        ? (access as ContentSessions).acquire(book)
        : null;
  }
}

abstract class ChapterContentRepository {
  Future<Map<String, BodyAnchor>?> indexedAnchors(
    String bookId,
    Chapter chapter,
    Set<String> fragments,
  ) async => null;

  Future<PictureIndex?> pictureIndex(String bookId, int contentVersion) async =>
      null;

  /// 文件仓库可在后台把逐章读取和匹配放在一起，避免整章文字往返界面。
  /// 内存替身保持原有逐章接口；null 表示没有专门的后台实现。
  Future<Map<String, Locator?>?> matchSourcePositions(
    String bookId,
    List<Chapter> chapters,
    List<Locator> anchors,
  ) async => null;

  /// 当前导入使用的来源摘要，用于跨会话复用双列页序。
  Future<String?> spreadSourceDigest(String bookId, Chapter chapter) async =>
      null;

  /// MOBI 续段已核实的章首。空表表示本段已核实，null 表示应沿用正文判断。
  Future<List<SpreadChapterStart>?> indexedSpreadStarts(
    String bookId,
    Chapter chapter,
  ) async => null;

  /// 读取单章正文。实现内部有小容量缓存，按需读取，不整本进内存。
  Future<ChapterContent> chapter(
    String bookId,
    Chapter chapter, {
    bool textOnly = false,
  });

  /// 阅读用的扫描图片等画布知道像素宽度才生成；文件型调用仍可取完整大小的图片。
  Future<ChapterContent> chapterForDisplay(
    String bookId,
    Chapter page, {
    bool textOnly = false,
  }) => chapter(bookId, page, textOnly: textOnly);

  /// 双页判断图文页的实际分页时，只需取得完整文字和图片尺寸。
  Future<ChapterContent> chapterForSpreadProbe(String bookId, Chapter page) =>
      chapterForDisplay(bookId, page);

  PdfScanLoader? pdfScanLoader(String bookId, int version, String path) => null;

  /// 有磁盘缓存的仓库核验来源后优先读图，其他仓库沿用按页渲染。
  Future<Uint8List> pdfThumbnail(
    String bookId,
    Chapter page,
    int width,
    Future<Uint8List> Function() render,
  ) => pageThumbnail(bookId, page, width, render);

  Future<Uint8List> pageThumbnail(
    String bookId,
    Chapter page,
    int width,
    Future<Uint8List> Function() render,
  ) async {
    await chapter(bookId, page, textOnly: true);
    return render();
  }

  /// 原页滚动偏移使用导入时的高宽比；仅滚动模式需要整书的这张小表。
  Future<List<double>?> pdfPageRatios(
    String bookId,
    List<Chapter> chapters,
  ) async => null;

  /// 每一个已确认的整页扫描图占一个阅读页。混排页继续按当前版式排版。
  Future<Set<int>> pdfScanPages(String bookId, List<Chapter> chapters) async =>
      const {};

  /// 简化分页需要正文的精确排版摘要。文件仓库可复用写缓存的字节。
  Future<ChapterContent> chapterForProgressLayout(
    String bookId,
    Chapter chapter,
  ) => this.chapter(bookId, chapter);

  /// 有可靠的小节字节位置时，简化分页可以按节读取。旧格式仍按章读取。
  Future<TxtChapterSource?> txtChapterSource(
    String bookId,
    Chapter chapter,
  ) async => null;

  Future<ChapterSections?> chapterSections(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) async =>
      format == BookFormat.txt ? txtChapterSource(bookId, chapter) : null;

  /// 只需要正文和位置边界的分页请求，不必先准备目录锚点与磁盘小节。
  Future<ChapterSections?> chapterSectionsForLayout(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) => chapterSections(bookId, chapter, format);

  /// 阅读画面完成交接后才安排分段缓存写入。
  void queuePublicationDraftSave(String bookId, Chapter chapter) {}

  /// 阅读窗口持有的章节不参与图片回收；空列表释放该窗口的保护。
  /// 文件仓库只登记已有/即将生成的资料，不在这里渲染邻页。
  Future<void> retainReadingChapters(
    String bookId,
    Object owner,
    List<Chapter> chapters,
  ) async {}

  /// 目录位置是可重建资料；内存仓库可直接使用默认的无缓存实现。
  Future<List<TocProgressEntry>?> readTocProgress(
    String bookId,
    String signature,
  ) async => null;
  Future<void> writeTocProgress(
    String bookId,
    String signature,
    List<TocProgressEntry> entries,
  ) async {}

  /// 读取嵌套目录（`manifest.json`）；没有目录时返回空列表，界面降级为平铺。
  Future<List<TocNode>> toc(String bookId, int contentVersion);

  /// 目录的可展开小节。调用方只传入需要分节的 TXT 章节。
  Future<Map<String, List<TxtTocSection>>> txtTocSections(
    String bookId,
    List<Chapter> chapters,
  ) async => {
    for (final entry in chapters)
      entry.id: TxtChapterSections.tocOf(
        await chapter(bookId, entry, textOnly: true),
      ),
  };

  /// Small locations from the same manifest as the TOC. The reading session has
  /// already verified its current source before preparing progress titles.
  Future<TocLocations?> tocLocations(String bookId, int contentVersion) async =>
      null;

  /// 拼出正文图片的绝对路径。
  ///
  /// [resourcePath] 是 `ContentBlock.resourcePath`（形如 `res/OEBPS/Images/p1.jpg`），
  /// 相对 `content/<版本>/`。同步方法，便于界面在 build 中直接使用。
  String resourceAbsolutePath(
    String bookId,
    int contentVersion,
    String resourcePath,
  );

  /// 拼出章节正文文件的绝对路径（调试与自检用）。
  String chapterAbsolutePath(String bookId, Chapter chapter);

  /// 丢弃缓存（书籍被删除或重新导入后调用）。
  void invalidate([String? bookId]);
}
