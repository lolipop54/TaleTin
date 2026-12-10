/// [ChapterContentRepository] 的文件实现。
///
/// 新书从来源索引按章读取，后台转换并缓存读过的章节；旧书仍兼容
/// 已保存的 JSON。两种路径使用相同正文规则，图片由界面按需解码。
library;

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/diagnostics/reader_work_trace.dart';
import '../../core/diagnostics/app_errors.dart';
import '../../core/io/publication_cache_path.dart';

import '../../domain/models/book_document.dart';
import '../../domain/models/book.dart';
import '../../domain/models/locator.dart';
import '../../engine/normalization/source_position_matcher.dart';
import '../../engine/styles/chapter_styler.dart';
import '../../engine/layout/math_typesetting.dart';
import '../../engine/layout/book_background.dart';
import '../../domain/repositories/chapter_content_repository.dart';
import '../../domain/services/text_preparation.dart';
import '../services/refresh_legacy_publication_styles.dart';
import '../../domain/models/source_content_index.dart';
import '../services/recover_publication_toc.dart';
import '../services/recover_txt_toc.dart';
import '../services/book_source_path.dart';
import '../services/enrich_epub_content.dart';
import '../services/toc_progress_cache.dart';
import '../services/chapter_content_worker.dart';
import '../services/chapter_manifest.dart';
import '../services/publication_cache.dart';
import '../../core/io/remote_picture.dart';
import '../../engine/parsers/epub/publication_spread_chapters.dart';
import '../../engine/parsers/pdf/pdf_file.dart';
import '../../engine/parsers/pdf/pdf_page_pictures.dart';
import '../../domain/services/toc_entry_index.dart';
import '../../domain/services/txt_chapter_sections.dart';
import '../../domain/services/chapter_sections.dart';
import '../../engine/parsers/epub/publication_section_store.dart';

part '../services/pdf_chapter_reading.dart';
part '../services/chapter_position_lookup.dart';
part '../services/chapter_toc_reading.dart';
part '../services/chapter_image_resources.dart';

class FileChapterContentRepository implements ChapterContentRepository {
  @override
  Future<Map<String, Locator?>?> matchSourcePositions(
    String bookId,
    List<Chapter> chapters,
    List<Locator> anchors,
  ) => _read(
    bookId,
    () =>
        _matchInBackground((libraryRoot, cacheRoot, bookId, chapters, anchors)),
  );

  FileChapterContentRepository({
    required this.libraryRoot,
    this.cacheCapacity = 4,
    this.textPreparation,
    this.cacheRoot,
    this.pageCountReadCache,
  });

  /// `files/library` 绝对路径
  final String libraryRoot;
  final String? cacheRoot;

  /// 算页专用。只读阅读器已有的正文，图片和其他临时文件仍归本次任务。
  final String? pageCountReadCache;
  Future<ChapterContentWorker>? _worker;
  final _storageModes = <String, Future<bool>>{};
  final _pdfBooks = <String>{};
  final _pdfReaders = <String, Future<PdfFile>>{};
  Future<PdfFile> acquirePdf(String bookId) =>
      _read(bookId, () async => (await _pdfFile(bookId)).retain());

  final _pdfClosings = <Future<void>>{};
  final _scanResources = <(String, int, String), Chapter>{};
  int _scanWrites = 0;

  @override
  Future<ChapterContent> chapterForDisplay(
    String bookId,
    Chapter page, {
    bool textOnly = false,
  }) {
    if (textOnly || page.textLength != 1 || page.href != 'pdf:${page.ordinal}') {
      return chapter(bookId, page, textOnly: textOnly);
    }
    return _read(bookId, () => _scanForDisplay(bookId, page));
  }

  @override
  PdfScanLoader? pdfScanLoader(String bookId, int version, String path) {
    final page = _scanResources[(bookId, version, path)];
    if (page == null) return null;
    return (width) => _read(bookId, () => _scanPixels(bookId, page, width));
  }

  @override
  Future<List<double>?> pdfPageRatios(String bookId, List<Chapter> chapters) =>
      _read(bookId, () async {
        if (!await _indexed(bookId, chapters.first)) return null;
        return await (await _contentWorker()).pdf('ratios', (bookId, chapters))
            as List<double>?;
      });

  @override
  Future<Set<int>> pdfScanPages(String bookId, List<Chapter> chapters) =>
      _scanOrdinals(bookId, chapters);

  @override
  Future<ChapterContent> chapterForSpreadProbe(String bookId, Chapter chapter) =>
      chapter.href == 'pdf:${chapter.ordinal}'
          ? _read(bookId, () => _pdfLayoutChapter(bookId, chapter))
          : chapterForDisplay(bookId, chapter);

  @override
  Future<void> retainReadingChapters(
    String bookId,
    Object owner,
    List<Chapter> chapters,
  ) => _retainPdfChapters(bookId, owner, chapters);
  final _manifests = <String, Future<ChapterManifest?>>{};
  final _publicationResources = <String, (String, Set<String>)>{};
  final _legacySvgPaths = <String, Map<String, String>>{};
  final _pendingChapters = <String, Future<ChapterContent>>{};
  final _migrations = <String, Future<void>>{};
  final _migrationCancellations = <String, void Function()>{};
  final _usedBooks = <String>{};
  Set<String> get usedBookIds => Set.unmodifiable(_usedBooks);

  Future<ChapterContentWorker> _contentWorker() =>
      _worker ??= ChapterContentWorker.open(
        libraryRoot: libraryRoot,
        cacheRoot: cacheRoot,
        pageCountReadCache: pageCountReadCache,
        preparation: textPreparation,
      );

  /// 同一次开书的正文和目录共用清单；换书只保留最近四份，更新/恢复时一并作废。
  Future<ChapterManifest?> _manifest(String directory) {
    final pending = _manifests.remove(directory) ?? _readManifest(directory);
    _manifests[directory] = pending;
    while (_manifests.length > 4) {
      _manifests.remove(_manifests.keys.first);
    }
    return pending;
  }

  Future<ChapterManifest?> _readManifest(String directory) async {
    final relative = p.relative(directory, from: libraryRoot);
    final parts = p.split(relative);
    return (await _contentWorker()).manifest(
      parts.first,
      p.joinAll(parts.skip(1)),
    );
  }

  /// 仅供更新前补充旧定位证据。只读旧版本的正文/缓存，不读取已改变的源文件。
  Future<ChapterContent?> cachedPreviousChapter(
    String bookId,
    Chapter chapter,
  ) async {
    final memory = _chapters['$bookId/${chapter.id}'];
    if (memory != null) return memory;
    if (await _indexed(bookId, chapter)) {
      return (await _contentWorker()).cachedPreviousChapter(bookId, chapter);
    }
    final file = File(chapterAbsolutePath(bookId, chapter));
    if (!await file.exists()) return null;
    return _decodeChapter(
      (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>(),
    );
  }

  @override
  Future<String?> spreadSourceDigest(String bookId, Chapter chapter) async {
    final path = p.dirname(chapterAbsolutePath(bookId, chapter));
    return (await _manifest(path))?.sourceIndex?.sourceDigest;
  }

  Future<bool> _indexed(String bookId, Chapter chapter) {
    final directory = p.dirname(chapterAbsolutePath(bookId, chapter));
    return _storageModes.putIfAbsent(directory, () async {
      final manifest = await _manifest(directory);
      final index = manifest?.sourceIndex;
      if (index == null) return false;
      if (index.format == 'pdf') _pdfBooks.add(bookId);
      if (index.format != 'txt') {
        _publicationResources['$bookId/${p.basename(directory)}'] = (
          p.dirname(
            PublicationCache.assets(
              PublicationCache.effectiveRoot(libraryRoot, cacheRoot),
              bookId,
              index.sourceDigest,
            ),
          ),
          {
            for (final entry in index.images.entries)
              if (entry.value[0] >= 0) 'res/${entry.key}',
          },
        );
      }
      return true;
    });
  }

  /// 单章正文缓存条数：阅读器实际只需要当前章与预排的相邻章。
  final int cacheCapacity;
  final TextPreparationService? textPreparation;

  /// Dart 的 Map 字面量本身按插入顺序遍历，直接当 LRU 用
  final _chapters = <String, ChapterContent>{};
  final _pending = <String, Set<Future<void>>>{};
  final _changing = <String>{};
  final _draftBooks = <String>{};
  Timer? _draftWriteTimer;
  (String, Chapter)? _draftToWrite;
  bool _closed = false;
  String? _tocKey;
  List<TocNode>? _toc;
  TocLocations? _tocLocations;
  final _pendingTocs = <String, Future<List<TocNode>>>{};
  final _txtSections = <String, Future<Map<String, List<TxtTocSection>>>>{};

  @override
  Future<ChapterContent> chapter(
    String bookId,
    Chapter chapter, {
    bool textOnly = false,
  }) => _requestChapter(bookId, chapter, textOnly: textOnly);

  @override
  Future<Uint8List> pdfThumbnail(
    String bookId,
    Chapter page,
    int width,
    Future<Uint8List> Function() render,
  ) => _read(bookId, () async {
    if (!await _indexed(bookId, page)) {
      await _readChapterFile(bookId, page, textOnly: true);
      return render();
    }
    return (await _contentWorker()).pdfThumbnail(bookId, page, width, render);
  });

  @override
  Future<ChapterContent> chapterForProgressLayout(
    String bookId,
    Chapter chapter,
  ) => _requestChapter(bookId, chapter, prepareLayoutDigest: true);

  @override
  Future<ChapterSections?> chapterSections(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) => _chapterSections(bookId, chapter, format, prioritizeLayout: false);

  @override
  Future<ChapterSections?> chapterSectionsForLayout(
    String bookId,
    Chapter chapter,
    BookFormat format,
  ) {
    _delayPublicationDraftSave();
    return _chapterSections(bookId, chapter, format, prioritizeLayout: true);
  }

  Future<ChapterSections?> _chapterSections(
    String bookId,
    Chapter chapter,
    BookFormat format, {
    required bool prioritizeLayout,
  }) async {
    if (format == BookFormat.txt) return txtChapterSource(bookId, chapter);
    if (!format.usesOriginalWebView) return null;
    return _read(bookId, () async {
      if (!await _indexed(bookId, chapter)) return null;
      final worker = await _contentWorker();
      final plan = await worker.publicationPlan(
        bookId,
        chapter,
        prioritizeLayout: prioritizeLayout,
      );
      if (plan == null || plan.rows.isEmpty) return null;
      if (plan.inMemory) _draftBooks.add(bookId);
      return PublicationChapterSections(
        plan.layoutIdentity,
        plan,
        (section) {
          if (prioritizeLayout) _delayPublicationDraftSave();
          return _read(
            bookId,
            () => worker.publicationSection(
              bookId,
              chapter,
              section,
              prioritizeLayout: prioritizeLayout,
            ),
          );
        },
        readForCount: (section) {
          _delayPublicationDraftSave();
          return _read(
            bookId,
            () => worker.publicationSection(
              bookId,
              chapter,
              section,
              prioritizeLayout: true,
              countOnly: true,
            ),
          );
        },
      );
    });
  }

  @override
  void queuePublicationDraftSave(String bookId, Chapter chapter) {
    if (_closed ||
        _changing.contains(bookId) ||
        !_draftBooks.contains(bookId)) {
      return;
    }
    _draftToWrite = (bookId, chapter);
    _delayPublicationDraftSave();
  }

  void _delayPublicationDraftSave() {
    final draft = _draftToWrite;
    if (draft == null) return;
    _draftWriteTimer?.cancel();
    // Give a second jump or turn priority over writing the reusable disk index.
    _draftWriteTimer = Timer(const Duration(milliseconds: 900), () async {
      final (bookId, chapter) = draft;
      if (_pending.isNotEmpty) {
        _delayPublicationDraftSave();
        return;
      }
      _draftToWrite = null;
      try {
        final hasMore = await _read(
          bookId,
          () async =>
              (await _contentWorker()).savePublicationDraft(bookId, chapter),
        );
        if (!hasMore) _draftBooks.remove(bookId);
      } on Exception {
        // This index is optional and can be rebuilt on the next read.
      } on StateError {
        // The book may have been closed or replaced while the timer ran.
      }
    });
  }

  @override
  Future<List<SpreadChapterStart>?> indexedSpreadStarts(
    String bookId,
    Chapter chapter,
  ) => _read(bookId, () async {
    if (!await _indexed(bookId, chapter)) return null;
    return (await _contentWorker()).indexedSpreadStarts(bookId, chapter);
  });

  @override
  Future<TxtChapterSource?> txtChapterSource(
    String bookId,
    Chapter chapter,
  ) async {
    if (chapter.textLength < kLongTxtChapterLength) return null;
    return _read(bookId, () async {
      final directory = p.dirname(chapterAbsolutePath(bookId, chapter));
      final index = (await _manifest(directory))?.sourceIndex;
      if (index?.format != 'txt') return null;
      final worker = await _contentWorker();
      final plan = await worker.txtChapterPlan(bookId, chapter);
      if (plan == null) return null;
      final (identity, starts) = plan;
      return TxtChapterSource(
        identity: identity,
        starts: List.unmodifiable(starts),
        readSection: (section) => _read(
          bookId,
          () async => (await _contentWorker()).txtSection(
            bookId,
            chapter,
            identity,
            starts,
            section,
          ),
        ),
      );
    });
  }

  Future<ChapterContent> _requestChapter(
    String bookId,
    Chapter chapter, {
    bool textOnly = false,
    bool prepareLayoutDigest = false,
  }) => traceReaderWork(
    'content.repository',
    () => _read(
      bookId,
      () => _pendingChapters.putIfAbsent(
        '$bookId/${chapter.contentPath}/${textOnly ? 'text' : 'body'}',
        () =>
            (textOnly
                    ? Future<ChapterContent>.value(
                        _chapters['$bookId/${chapter.id}'] ??
                            _readChapterFile(bookId, chapter, textOnly: true),
                      )
                    : _chapter(bookId, chapter, prepareLayoutDigest))
                .whenComplete(() {
                  _pendingChapters.remove(
                    '$bookId/${chapter.contentPath}/${textOnly ? 'text' : 'body'}',
                  );
                }),
      ),
    ),
    {
      'chapter': chapter.ordinal,
      'textOnly': textOnly,
      'migrating': _migrations.containsKey(bookId),
      'coalesced': _pendingChapters.containsKey(
        '$bookId/${chapter.contentPath}/${textOnly ? 'text' : 'body'}',
      ),
    },
  );

  @override
  Future<List<TocProgressEntry>?> readTocProgress(
    String bookId,
    String signature,
  ) => _read(
    bookId,
    () async => cacheRoot == null
        ? null
        : TocProgressCache(cacheRoot!).read(bookId, signature),
  );
  @override
  Future<void> writeTocProgress(
    String bookId,
    String signature,
    List<TocProgressEntry> entries,
  ) async {
    // 标题任务在调用前复查Reader的存活状态；这里再拒绝交接期间的新写入，
    // 已经开始的写盘纳入同一等待，清理完成后不能迟到写回。
    if (cacheRoot != null && !_closed && !_changing.contains(bookId)) {
      await _read(
        bookId,
        () => TocProgressCache(cacheRoot!).write(bookId, signature, entries),
      );
    }
  }

  Future<T> _read<T>(String bookId, Future<T> Function() action) async {
    _usedBooks.add(bookId);
    while (_migrations.containsKey(bookId)) {
      _migrationCancellations[bookId]?.call();
      await _migrations[bookId];
    }
    if (_closed) throw StateError('正文服务已关闭');
    if (_changing.contains(bookId)) throw StateError('这本书正在更新正文，请稍后再试');
    final task = action();
    final done = task.then<void>((_) {}, onError: (Object _) {});
    (_pending[bookId] ??= {}).add(done);
    try {
      return await task;
    } finally {
      _pending[bookId]?.remove(done);
      if (_pending[bookId]?.isEmpty == true) _pending.remove(bookId);
    }
  }

  /// 等所有章节/目录读取结束再改文件，旧读取不能在清缓存后重新填回旧正文。
  Future<void Function()> prepareContentChange(String bookId) async {
    if (!_changing.add(bookId)) throw StateError('这本书正在更新正文');
    try {
      await _migrations[bookId];
      await Future.wait(_pending[bookId]?.toList() ?? <Future<void>>[]);
      await _closePdfReaders(bookId);
      invalidate(bookId);
      // 删除和重解析也回收该书的磁盘缓存，不能只关闭内存中的旧章节。
      await (await _contentWorker()).clearCache(bookId);
      if (cacheRoot != null) await TocProgressCache(cacheRoot!).clear(bookId);
    } catch (_) {
      _changing.remove(bookId);
      rethrow;
    }
    return () {
      invalidate(bookId);
      _changing.remove(bookId);
    };
  }

  /// 关闭后拒绝新读取，等所有已开始的文件读取结束再换书库目录。
  Future<void> close() async {
    _closed = true;
    await Future.wait(_migrations.values.toList());
    await Future.wait(_pending.values.expand((tasks) => tasks).toList());
    await _closePdfReaders(null);
    await Future.wait(_pdfClosings.toList());
    invalidate();
    if (_worker != null) await (await _worker!).close();
    _worker = null;
  }

  Future<ChapterContent> _chapter(
    String bookId,
    Chapter chapter,
    bool prepareLayoutDigest,
  ) async {
    if (await _indexed(bookId, chapter)) {
      if (_pdfBooks.contains(bookId)) return _pdfChapter(bookId, chapter);
      return (await _contentWorker()).chapter(
        bookId,
        chapter,
        prepareLayoutDigest: prepareLayoutDigest,
      );
    }
    final key = '$bookId/${chapter.id}';
    final cached = _chapters[key];
    if (cached != null) {
      // 命中后移到队尾，LRU 淘汰的是最久未用的那一章
      _chapters.remove(key);
      _chapters[key] = cached;
      await _prepareLegacySvgs(bookId, chapter, cached);
      return cached;
    }
    var content = await _readChapterFile(bookId, chapter);
    if (chapter.href != null &&
        (content.displaySourceJson == null ||
            content.displaySourceJson?['spreadChapters'] == null ||
            content.displaySourceJson?['htmlPresentation'] != 7 ||
            (content.displaySourceJson?['coverPage'] == null &&
                content.displaySourceJson?['coverImage'] == null &&
                (chapter.ordinal == 0 || content.blocks.length == 1) &&
                content.blocks.any((b) => b.kind == BlockKind.image)) ||
            (content.displaySourceJson?['tableGridRevision'] != 3 &&
                (content.tables.isNotEmpty ||
                    (content.displaySourceJson?['elements'] as List? ??
                            const [])
                        .any((e) => e['tag'] == 'table'))) ||
            content.displaySourceJson?['linkSemantics'] != true ||
            content.displaySourceJson?['codeLines'] == null ||
            (content.displaySourceJson?['computed'] == true &&
                content.displaySourceJson?['fontSizeDeclarations'] == null &&
                content.displaySourceJson?['css'] == null))) {
      final directory = p.join(libraryRoot, bookId);
      var source = bookSourcePath(directory, 'epub');
      if (!await File(source).exists()) {
        for (final extension in ['mobi', 'azw3']) {
          final candidate = bookSourcePath(directory, extension);
          if (await File(candidate).exists()) {
            source = candidate;
            break;
          }
        }
      }
      content = await refreshLegacyPublicationStyles(
        content,
        chapter,
        p.dirname(chapterAbsolutePath(bookId, chapter)),
        source,
      );
    }
    if (chapter.href != null &&
        content.epubDetailsRevision < kEpubDetailsRevision) {
      final raw = content;
      final directory = p.dirname(chapterAbsolutePath(bookId, chapter));
      final source = bookSourcePath(p.join(libraryRoot, bookId), 'epub');
      content = await Isolate.run(
        () => enrichEpubContent(raw, chapter, directory, source),
      );
    }
    final href = chapter.href;
    if (href != null && content.pdfPage == null) {
      final manifest = await _manifest(
        p.dirname(chapterAbsolutePath(bookId, chapter)),
      );
      content = withPublicationSpreadChapters(
        manifest?.fixedLayout == true ? withFixedImagePage(content) : content,
        manifest?.spreadTitles[chapter.id] ?? const [],
        continuation:
            isKindleContinuation(href) &&
            await _legacyKindleSource(bookId, content),
      );
    }
    await _prepareLegacySvgs(bookId, chapter, content);
    _chapters[key] = content;
    while (_chapters.length > cacheCapacity) {
      _chapters.remove(_chapters.keys.first);
    }
    return content;
  }

  Future<bool> _legacyKindleSource(
    String bookId,
    ChapterContent content,
  ) async {
    if (content.displaySourceJson?['legacyMobi'] == true) return true;
    final directory = p.join(libraryRoot, bookId);
    for (final kind in ['mobi', 'azw3']) {
      final source = bookSourcePath(directory, kind);
      if (p.extension(source).toLowerCase() == '.$kind' &&
          await File(source).exists()) {
        return true;
      }
    }
    return false;
  }

  Future<ChapterContent> _readChapterFile(
    String bookId,
    Chapter chapter, {
    bool textOnly = false,
  }) async {
    if (await _indexed(bookId, chapter)) {
      if (!textOnly && _pdfBooks.contains(bookId)) {
        return _pdfChapter(bookId, chapter);
      }
      return (await _contentWorker()).chapter(
        bookId,
        chapter,
        textOnly: textOnly,
      );
    }
    final file = File(chapterAbsolutePath(bookId, chapter));
    if (!await file.exists()) {
      throw ContentFailure(ContentErrorCode.missing, file.path);
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        throw ContentFailure(ContentErrorCode.corrupted, file.path);
      }
      return _decodeChapter(decoded.cast<String, Object?>());
    } on FormatException catch (error) {
      throw ContentFailure(
        ContentErrorCode.corrupted,
        '$file.path：${error.message}',
      );
    }
  }

  @override
  Future<List<TocNode>> toc(String bookId, int contentVersion) =>
      _read(bookId, () {
        final key = '$bookId/$contentVersion';
        return _pendingTocs.putIfAbsent(
          key,
          () => _readToc(bookId, contentVersion).whenComplete(() {
            _pendingTocs.remove(key);
          }),
        );
      });

  @override
  Future<Map<String, List<TxtTocSection>>> txtTocSections(
    String bookId,
    List<Chapter> chapters,
  ) => _read(bookId, () async {
    if (chapters.isEmpty) return const {};
    final directory = p.dirname(chapterAbsolutePath(bookId, chapters.first));
    final key = '$bookId/$directory';
    final cached = _txtSections.remove(key);
    late final Future<Map<String, List<TxtTocSection>>> reading;
    reading =
        cached ??
        _loadTxtTocSections(bookId, directory, chapters).catchError((
          Object error,
          StackTrace stack,
        ) {
          if (identical(_txtSections[key], reading)) _txtSections.remove(key);
          Error.throwWithStackTrace(error, stack);
        });
    _txtSections[key] = reading;
    while (_txtSections.length > 2) {
      _txtSections.remove(_txtSections.keys.first);
    }
    return reading;
  });

  @override
  Future<TocLocations?> tocLocations(String bookId, int contentVersion) async {
    await toc(bookId, contentVersion);
    return _tocKey == '$bookId/$contentVersion' ? _tocLocations : null;
  }

  @override
  String resourceAbsolutePath(
    String bookId,
    int contentVersion,
    String resourcePath,
  ) => _imagePath(bookId, contentVersion, resourcePath);

  @override
  String chapterAbsolutePath(String bookId, Chapter chapter) =>
      p.join(libraryRoot, bookId, chapter.contentPath);

  @override
  void invalidate([String? bookId]) {
    _scanResources.removeWhere((key, _) => bookId == null || key.$1 == bookId);
    _legacySvgPaths.removeWhere(
      (key, _) => bookId == null || key.startsWith('$bookId/'),
    );
    if (bookId == null || _draftToWrite?.$1 == bookId) {
      _draftWriteTimer?.cancel();
      _draftToWrite = null;
    }
    if (bookId == null) {
      _draftBooks.clear();
    } else {
      _draftBooks.remove(bookId);
    }
    unawaited(_closePdfReaders(bookId));
    if (bookId == null) {
      _pdfBooks.clear();
    } else {
      _pdfBooks.remove(bookId);
    }
    _manifests.removeWhere(
      (directory, _) =>
          bookId == null || p.isWithin(p.join(libraryRoot, bookId), directory),
    );
    _publicationResources.removeWhere(
      (key, _) => bookId == null || key.startsWith('$bookId/'),
    );
    _storageModes.removeWhere(
      (directory, _) =>
          bookId == null || p.isWithin(p.join(libraryRoot, bookId), directory),
    );
    if (_worker != null) {
      unawaited(_worker!.then((worker) => worker.invalidate(bookId)));
    }
    if (bookId == null) {
      _chapters.clear();
    } else {
      _chapters.removeWhere((key, _) => key.startsWith('$bookId/'));
    }
    _tocKey = null;
    _toc = null;
    _tocLocations = null;
    _txtSections.removeWhere(
      (key, _) => bookId == null || key.startsWith('$bookId/'),
    );
  }

  /// 设置页复用既有「清理缓存」，正文任务排队执行，不与写入抢同一文件。
  Future<void> clearChapterCache() async {
    await (await _contentWorker()).clearCache();
  }

  /// 迁移等待旧读取结束，新读取等待迁移结束。和删除不同，等待期间继续显示旧页。
  Future<int> migrateContent(
    String bookId,
    int version,
    Future<int> Function() action, {
    void Function()? onReadRequested,
  }) async {
    if (_closed || _changing.contains(bookId)) return 0;
    final finished = Completer<void>();
    _migrations[bookId] = finished.future;
    if (onReadRequested != null) {
      _migrationCancellations[bookId] = onReadRequested;
    }
    try {
      await Future.wait(_pending[bookId]?.toList() ?? <Future<void>>[]);
      // 旧 TXT 的目录补齐依赖旧块；在删除旧 JSON 前完成并保存。
      await _readToc(bookId, version);
      final bytes = await action();
      invalidate(bookId);
      return bytes;
    } finally {
      _migrationCancellations.remove(bookId);
      _migrations.remove(bookId);
      finished.complete();
    }
  }
}

/// 解码一章正文：补样式表（旧缓存没有时按旧字段建表），然后丢掉旧显示字段。
///
/// 读出后的正文只有样式表与 `styleId`；测量和绘制都从样式表取样式，
/// 旧字段只在解析/迁移阶段作为「建表原料」使用。
ChapterContent _decodeChapter(Map<String, Object?> json) =>
    ChapterStyler.toStylesOnly(ChapterStyler.apply(ChapterStyler.decode(json)));
