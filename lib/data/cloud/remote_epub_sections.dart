part of 'remote_epub.dart';

extension _RemoteEpubSections on RemoteEpub {
  Future<ChapterSections?> _sections(
    Chapter chapter,
    Future<ChapterContent> Function() load,
  ) async {
    final path = chapter.id;
    if (fixedLayout ||
        !_package.spine[chapter.ordinal].isXhtml ||
        !needsPublicationSections(chapter.textLength, sizes[path] ?? 0)) {
      return null;
    }
    final current = _sectionJobs.remove(path) ?? _readSections(chapter, load);
    _sectionJobs[path] = current;
    // 小节读取器可能持有原章块和样式索引，只保留当前章及换向时的相邻章。
    if (_sectionJobs.length > 2) _sectionJobs.remove(_sectionJobs.keys.first);
    try {
      return await current;
    } catch (_) {
      if (identical(current, _sectionJobs[path])) _sectionJobs.remove(path);
      rethrow;
    }
  }

  Future<ChapterSections?> _readSections(
    Chapter chapter,
    Future<ChapterContent> Function() load,
  ) async {
    final file = zip.file;
    final disk = file is RangeFile && file.cacheKey != null ? file.disk : null;
    final path = chapter.id;
    final digest = pictureCatalog.digest;
    // 路径来自书内，不得直接作为缓存目录。版本变更后使用独立的分节目录。
    final store = disk == null
        ? null
        : PublicationSectionStore(
            disk.sectionRoot,
            path,
            digest,
            storageKey: cloudKey('epub:$kTocRevision:$digest:$path'),
          );

    Future<PublicationChapterSections?> prepare() async {
      final body = await load();
      final draft = _drafts[body];
      if (draft == null) return null;
      final slicer = PublicationSectionSlicer(body, draft.cuts);
      final source = _documents[path];
      if (disk != null && store != null && source != null) {
        // 首屏直接使用已切好的内存索引。落盘不需要再次向网盘请求正文。
        disk.prepareSections(() async {
          final html = await source;
          return _persist(store, chapter, html, body, draft.cuts);
        });
      }
      return PublicationChapterSections(
        draft.plan.layoutIdentity,
        draft.plan,
        (i) => _withImages(slicer.read(i)),
        readForCount: (i) => _withImages(slicer.read(i), countOnly: true),
      );
    }

    if (store == null || chapter.estimatedLength) return prepare();
    final plan = await _storedPlan(store, chapter);
    if (plan == null || plan.rows.isEmpty) return prepare();
    Future<PublicationChapterSections?>? recovering;
    Future<ChapterContent> read(int i, {required bool countOnly}) async {
      ChapterContent body;
      try {
        body = await _storedPiece(store, i, plan.rows[i]);
      } on Object catch (error) {
        if (error is! FormatException &&
            error is! FileSystemException &&
            error is! TypeError &&
            error is! RangeError) {
          rethrow;
        }
        // 容量清理可能只移除了其中一个文件，共用一次重新准备的结果。
        final replacement = await (recovering ??= prepare());
        if (replacement == null ||
            replacement.identity != plan.layoutIdentity) {
          throw const FormatException('分节已变化，请重新打开本章');
        }
        return countOnly
            ? replacement.readSectionForCount(i)
            : replacement.readSection(i);
      }
      return _withImages(body, countOnly: countOnly);
    }

    return PublicationChapterSections(
      plan.layoutIdentity,
      plan,
      (i) => read(i, countOnly: false),
      readForCount: (i) => read(i, countOnly: true),
    );
  }

  static Future<PublicationSectionPlan?> _storedPlan(
    PublicationSectionStore store,
    Chapter chapter,
  ) => Isolate.run(() => store.plan(chapter));

  static Future<ChapterContent> _storedPiece(
    PublicationSectionStore store,
    int index,
    PublicationSectionRow row,
  ) => Isolate.run(() => store.read(index, row));

  static Future<int> _persist(
    PublicationSectionStore store,
    Chapter chapter,
    String html,
    ChapterContent body,
    List<int> cuts,
  ) => Isolate.run(() {
    final anchors = publicationImportAnchors(
      html,
      chapter,
      chapter.id,
      images: {
        for (final name in chapterImageResources(body))
          if (name.startsWith('res/')) name.substring(4),
      },
      legacyMobi: false,
    );
    var written = 0;
    try {
      store.write(body, cuts, anchors, onWrite: (size) => written += size);
    } on FileSystemException {
      // 即使清单未发布，已落盘的部分也应参与容量回收。
    }
    return written;
  });
}
