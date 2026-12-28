import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../domain/models/book.dart';
import '../../domain/repositories/chapter_content_repository.dart'
    show PdfScanLoader, TocLocations;
import '../../domain/services/content_session.dart';
import '../../domain/models/book_document.dart';
import '../../domain/models/locator.dart';
import '../../domain/models/picture_reading.dart';
import '../../domain/services/chapter_sections.dart';
import '../../domain/services/txt_chapter_sections.dart';
import '../../engine/parsers/pdf/pdf_file.dart';
import '../repositories/file_chapter_content_repository.dart';
import '../database/app_database.dart';
import 'online_reading_records.dart';
import '../services/publication_documents.dart';
import '../services/publication_font_loader.dart' show FontResourceReader;
import 'cloud_store.dart';
import 'online_book.dart';
import 'remote_kindle.dart';
import 'remote_file.dart';

/// 主阅读器和听书服务共用远端句柄。最后一个使用者离开后释放，
/// 没有注册的书仍走原来的文件仓库，包括本地下载的副本。
class ReaderContents extends FileChapterContentRepository
    implements ContentSessions, PublicationResources {
  ReaderContents({
    required super.libraryRoot,
    super.cacheRoot,
    super.textPreparation,
    this.database,
  });
  final AppDatabase? database;
  final online = <String, OnlineBook>{};
  @override
  PublicationDocuments? documentsOf(String id) {
    final book = online[id];
    if (book == null) return null;
    return PublicationDocuments(
      identity: book,
      ordinal: book.linkOrdinal,
      document: book.linkDocument,
      target: book.linkTarget,
      styled: (path, fragment, note, env) async =>
          book.epub?.styledFootnote(path, fragment, note, env),
      prepare: (i) async {
        await book.body(i);
      },
    );
  }

  @override
  ({Object identity, FontResourceReader read})? fontsOf(String id) {
    final book = online[id];
    if (book == null || book.epub == null && book.text?.kindle == null) {
      return null;
    }
    return (identity: book.fontIdentity, read: book.fontResource);
  }

  final _users = <OnlineBook, int>{};
  Future<CloudStore>? _storage;
  bool _closed = false;

  // 和应用的正文仓库同寿命。只在真正使用网盘时打开账号库。
  Future<CloudStore> cloudStore() => _storage ??= _openStore();
  Future<CloudStore> _openStore() async {
    final store = CloudStore(
      Directory(p.join(p.dirname(libraryRoot), 'cloud')),
      cacheRoot: cacheRoot,
      libraryRoot: libraryRoot,
    );
    try {
      await store.open();
      return store;
    } catch (_) {
      _storage = null;
      await store.close();
      rethrow;
    }
  }

  /// 主库删除提交后才清除独立连接记录。未使用网盘时不建立账号库。
  Future<void> forgetBook(String id) async {
    if (_storage == null &&
        !await File(p.join(p.dirname(libraryRoot), 'cloud', 'cloud.sqlite'))
            .exists()) {
      return;
    }
    final store = await cloudStore();
    final source = online.remove(id);
    if (source != null) _users.remove(source);
    await store.forgetBook(id);
  }

  /// 先登记再打开，听书与阅读同时进入时合并挂载、校验和首章请求。
  OnlineBook retain(String id, OnlineBook Function() create) {
    if (_closed) throw const CloudError('书籍已关闭');
    final current = online.putIfAbsent(id, () {
      final book = create();
      if (database case final db?) OnlineReadingRecords(book, db).attach();
      return book;
    });
    _users[current] = (_users[current] ?? 0) + 1;
    return current;
  }

  @override
  ContentSession? active(String id) => online[id]?.openedContent;
  @override
  Future<ContentLease?> acquire(Book source) async {
    if (!source.isOnline) return null;
    final opened = await _acquire(source.id);
    return ContentLease(() => release(opened));
  }

  Future<OnlineBook> _acquire(String id) async {
    final store = online.containsKey(id) ? null : await cloudStore();
    final book = retain(id, () {
      final link = store!.link(id);
      return OnlineBook(
        store,
        link.account,
        RemoteEntry(link.path, directory: link.directory),
        bookId: id,
        refresh: true,
      );
    });
    try {
      await book.open();
      if (book.validationError case final error?) throw error;
      book.prepared();
      book.content.prepareIndex().ignore();
      return book;
    } catch (_) {
      await release(book);
      rethrow;
    }
  }

  Future<void> release(OnlineBook book) async {
    final users = _users[book];
    if (users == null) return;
    if (users > 1) {
      _users[book] = users - 1;
      return;
    }
    _users.remove(book);
    if (identical(online[book.id], book)) online.remove(book.id);
    await book.close();
  }

  @override
  Future<ChapterContent> chapter(
    String bookId,
    Chapter chapter, {
    bool textOnly = false,
  }) =>
      online[bookId]?.displayChapter(chapter, textOnly: textOnly) ??
      super.chapter(bookId, chapter, textOnly: textOnly);

  @override
  Future<ChapterContent> chapterForDisplay(
    String bookId,
    Chapter page, {
    bool textOnly = false,
  }) =>
      online[bookId]?.displayChapter(page, textOnly: textOnly) ??
      super.chapterForDisplay(bookId, page, textOnly: textOnly);

  @override
  Future<ChapterContent> chapterForProgressLayout(
    String bookId,
    Chapter chapter,
  ) =>
      online[bookId]?.displayChapter(chapter) ??
      super.chapterForProgressLayout(bookId, chapter);

  @override
  Future<ChapterContent> chapterForSpreadProbe(
    String bookId,
    Chapter chapter,
  ) =>
      online[bookId]?.displayChapter(chapter) ??
      super.chapterForSpreadProbe(bookId, chapter);

  @override
  Future<void> retainReadingChapters(
    String bookId,
    Object owner,
    List<Chapter> chapters,
  ) => online.containsKey(bookId)
      ? Future.value()
      : super.retainReadingChapters(bookId, owner, chapters);

  @override
  PdfScanLoader? pdfScanLoader(String bookId, int version, String path) {
    final source = online[bookId];
    if (source == null) return super.pdfScanLoader(bookId, version, path);
    final page = source.scanPages[path];
    final file = source.pdf;
    if (page == null || file == null) return null;
    return (width) => file.raster(page, width);
  }

  @override
  Future<Set<int>> pdfScanPages(String bookId, List<Chapter> chapters) =>
      online.containsKey(bookId)
      ? Future.value(online[bookId]!.scanPages.values.toSet())
      : super.pdfScanPages(bookId, chapters);

  @override
  Future<String?> spreadSourceDigest(String bookId, Chapter chapter) =>
      online.containsKey(bookId)
      ? Future.value()
      : super.spreadSourceDigest(bookId, chapter);

  @override
  Future<PictureIndex?> pictureIndex(String bookId, int contentVersion) =>
      online.containsKey(bookId)
      ? Future.value(online[bookId]!.pictures)
      : super.pictureIndex(bookId, contentVersion);

  @override
  Future<ChapterSections?> chapterSectionsForLayout(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) => online.containsKey(bookId)
      ? online[bookId]!.sections(chapter)
      : super.chapterSectionsForLayout(bookId, chapter, format);

  @override
  Future<ChapterSections?> chapterSections(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) => online.containsKey(bookId)
      ? online[bookId]!.sections(chapter)
      : super.chapterSections(bookId, chapter, format);

  @override
  Future<Map<String, List<TxtTocSection>>> txtTocSections(
    String bookId,
    List<Chapter> chapters,
  ) => online.containsKey(bookId)
      ? Future.value(
          online[bookId]?.textIndex == null
              ? const {}
              : online[bookId]?.text?.tocSections ?? const {},
        )
      : super.txtTocSections(bookId, chapters);

  @override
  Future<TocLocations?> tocLocations(String bookId, int contentVersion) async {
    final source = online[bookId];
    if (source == null) return super.tocLocations(bookId, contentVersion);
    final anchors =
        source.epub?.anchorPositions ??
        source.text?.kindle?.anchorPositions ??
        source.pdfPositions;
    return anchors == null
        ? null
        : (
            anchors: anchors,
            headings:
                source.epub?.fullIndex?.tocHeadings ??
                const <String, Map<String, double>>{},
          );
  }

  @override
  Future<List<TocNode>> toc(String bookId, int contentVersion) async {
    final source = online[bookId];
    if (source == null) return super.toc(bookId, contentVersion);
    return source.navigation();
  }

  @override
  String resourceAbsolutePath(
    String bookId,
    int contentVersion,
    String resourcePath,
  ) =>
      online[bookId]?.resolve(resourcePath) ??
      super.resourceAbsolutePath(bookId, contentVersion, resourcePath);

  @override
  Future<PdfFile> acquirePdf(String bookId) {
    final file = online[bookId]?.pdf;
    return file == null
        ? super.acquirePdf(bookId)
        : Future.value(file.retain());
  }

  @override
  Future<List<double>?> pdfPageRatios(String bookId, List<Chapter> chapters) {
    final file = online[bookId]?.pdf;
    if (file == null) return super.pdfPageRatios(bookId, chapters);
    // 渐进模式下尚未加载的页沿用 PDFium 的估计尺寸，不能为目录拉取整本。
    return Future.value([
      for (final p in file.document.pages)
        p.width > 0 ? p.height / p.width : 1.414,
    ]);
  }

  @override
  Future<Uint8List> pageThumbnail(
    String bookId,
    Chapter page,
    int width,
    Future<Uint8List> Function() render,
  ) => online.containsKey(bookId)
      ? render()
      : super.pageThumbnail(bookId, page, width, render);

  @override
  Future<Map<String, Locator?>?> matchSourcePositions(
    String bookId,
    List<Chapter> chapters,
    List<Locator> anchors,
  ) => online.containsKey(bookId)
      ? Future.value()
      : super.matchSourcePositions(bookId, chapters, anchors);

  @override
  Future<void> close() async {
    _closed = true;
    _users.clear();
    final active = online.values.toList();
    online.clear();
    for (final session in active) {
      await session.close();
    }
    await (await _storage)?.close();
    await super.close();
  }
}
