part of 'reader_session_view_model.dart';

/// 阅读页提前准备并保留标题索引，面板打开和拖动期间只查内存。
///
/// 目录条目与位置的换算（[TocProgressEntry]、[tocEntryIndexAt]）已移到
/// `domain/services/toc_entry_index.dart`，听书那边复用同一套纯计算。
// 只让目录或章节清单的变化触发全书索引重算。跨文件跳转只精确化
// 当前正文里的多个落点，不重复解析其余文件或重新计算全书签名。
final _baseTitlesProvider = FutureProvider.autoDispose
    .family<List<TocProgressEntry>, String>(
      (ref, id) => _loadProgressTitles(ref, id),
    );

final progressTitlesProvider = FutureProvider.autoDispose
    .family<List<TocProgressEntry>, String>(
      (ref, bookId) => traceTurnStep(
        'load toc-index',
        () => BookOpeningDiagnostics.measure(
          bookId,
          'reader.toc_index',
          () => _visibleTitles(ref, bookId),
        ),
      ),
    );

Future<List<TocProgressEntry>> _visibleTitles(Ref ref, String id) async {
  final base = await ref.watch(_baseTitlesProvider(id).future);
  if (!ref.mounted || base.isEmpty) return base;
  final repo = ref.read(chapterContentRepositoryProvider);
  final source = repo.session(id);
  if (source == null || source.hasAnchorIndex) return base;
  final chapter = ref.watch(
    readerSessionProvider(id).select((s) => s.value?.chapter),
  );
  if (chapter == null || chapter.href == null) return base;
  final start = base.indexWhere((t) => t.chapterId == chapter.id);
  if (start < 0) return base;
  var end = start + 1;
  while (end < base.length && base[end].chapterId == chapter.id) {
    end++;
  }
  if (end == start + 1 && (base[start].anchorId?.isEmpty ?? true)) return base;
  final session = ref.read(readerSessionProvider(id)).value!;
  final points = await source.positionsFor(chapter);
  if (!ref.mounted) return base;
  if (points == null && end == start + 1) return base;
  final anchors = points == null
      ? (await repo.tocLocations(
          id,
          session.book.contentVersion,
        ))?.anchors[chapter.id]
      : {for (final e in points.entries) e.key: e.value.fraction};
  final prepared =
      anchors != null &&
      base
          .getRange(start, end)
          .every((e) => e.anchorId == null || anchors.containsKey(e.anchorId));
  final entries = await prepareChapterTocEntries(
    bookId: id,
    version: session.book.contentVersion,
    chapter: chapter,
    titles: [
      for (var i = start; i < end; i++)
        (title: base[i].title, anchorId: base[i].anchorId),
    ],
    isTxt: false,
    html: prepared || points != null
        ? null
        : await source.document(chapter.href!),
    preparedAnchorPositions: prepared || points != null ? anchors : null,
    readContent: () => repo.chapter(id, chapter, textOnly: true),
  );
  return [
    ...base.take(start),
    for (final entry in entries)
      (
        progress: session.bookProgressAt(chapter.ordinal, entry.progress),
        chapterId: chapter.id,
        anchorId: entry.anchorId,
        title: entry.title,
      ),
    ...base.skip(end),
  ];
}

/// 正文和原书网页可先准备本页的精确章名，揭开首屏前再等全书索引。
final pageProgressTitlesProvider = FutureProvider.autoDispose
    .family<List<TocProgressEntry>, (String, int)>((ref, key) {
      final (bookId, ordinal) = key;
      final all = ref.watch(
        progressTitlesProvider(bookId).select((s) => s.value),
      );
      if (all != null &&
          ref
                  .read(chapterContentRepositoryProvider)
                  .session(bookId)
                  ?.hasAnchorIndex ==
              false) {
        final session = ref.watch(
          readerSessionProvider(bookId).select((s) => s.value?.chapters),
        );
        if (session != null &&
            ordinal >= 0 &&
            ordinal < session.length &&
            all.any(
              (e) =>
                  e.chapterId == session[ordinal].id &&
                  e.anchorId?.isNotEmpty == true,
            ) &&
            ordinal !=
                ref.watch(
                  readerSessionProvider(bookId)
                      .select((s) => s.value?.chapterIndex),
                )) {
          return _loadProgressTitles(ref, bookId, ordinal: ordinal);
        }
      }
      return all ??
          BookOpeningDiagnostics.measure(
            bookId,
            'reader.page_title',
            () => _loadProgressTitles(ref, bookId, ordinal: ordinal),
          );
    });

Future<List<TocProgressEntry>> _loadProgressTitles(
  Ref ref,
  String bookId, {
  int? ordinal,
}) async {
  final chapters = ref.watch(
    readerSessionProvider(bookId).select((s) => s.value?.chapters),
  );
  if (chapters == null) return [];
  final repository = ref.read(chapterContentRepositoryProvider);
  final session = ref.read(readerSessionProvider(bookId)).value!;
  final input = repository.session(bookId);
  final partial = input?.hasAnchorIndex == false;
  // 缺目录时可先显示正文。订阅完成结果，不为取得页眉而把开书卡在目录请求上。
  final toc = partial
      ? ref.watch(readerDisplayTocProvider(bookId).select((s) => s.value))
      : await ref.watch(readerDisplayTocProvider(bookId).future);
  if (!ref.mounted || toc == null || partial && toc.isEmpty) return [];
  final (names, signature) = await prepareTocIndex(session.book, chapters, toc);
  if (!ref.mounted) return [];
  final active = ordinal;
  final cached = partial
      ? null
      : await repository.readTocProgress(bookId, signature);
  if (!ref.mounted) return [];
  if (cached != null) {
    traceTurn('load toc-index cache-hit');
    return cached;
  }
  // The manifest already came through the content repository. Complete
  // import metadata needs no second original-book worker or native index.
  final locations = await repository.tocLocations(
    bookId,
    session.book.contentVersion,
  );
  if (!ref.mounted) return [];
  bool hasLocations(Chapter chapter) {
    final positions = locations?.anchors[chapter.id];
    if (positions == null) return false;
    return (names[chapter.id] ?? <TocTitleRef>[]).every(
      (title) =>
          title.anchorId == null ||
          title.anchorId!.isEmpty ||
          positions.containsKey(title.anchorId),
    );
  }

  // 未单列目录的内部续段沿用前一条；书前没有前项时沿用首条。
  final indices = ordinal == null
      ? Iterable<int>.generate(chapters.length)
      : _pageTitleChapters(chapters, names, toc.isEmpty, ordinal, partial);
  final needsAnchors =
      !partial &&
      session.book.format.usesOriginalWebView &&
      indices
          .map((i) => chapters[i])
          .any(
            (c) =>
                c.href != null &&
                (names[c.id]?.any((t) => t.anchorId?.isNotEmpty == true) ??
                    false) &&
                !hasLocations(c),
          );
  final source = needsAnchors
      ? await ref
            .read(epubSourceRepositoryProvider)
            .open(
              bookId: bookId,
              contentVersion: session.book.contentVersion,
              chapters: chapters,
            )
      : null;
  final result = <TocProgressEntry>[];
  try {
    final prepared =
        locations?.anchors ??
        await source?.preparedTocPositions() ??
        const <String, Map<String, double?>>{};
    final headings =
        locations?.headings ??
        await source?.preparedTocHeadings() ??
        const <String, Map<String, double>>{};
    for (final i in indices) {
      final chapter = chapters[i], titles = names[chapters[i].id];
      // 有正式目录时，内部读取续段不能成为“下一章”的独立目标。
      if (titles == null && toc.isNotEmpty) continue;
      if (titles == null ||
          titles.length == 1 && (titles.single.anchorId?.isEmpty ?? true)) {
        result.add((
          progress: session.bookProgressAt(i, 0),
          title: titles?.single.title ?? chapter.title,
          chapterId: chapter.id,
          anchorId: titles?.single.anchorId,
        ));
        continue;
      }
      final points = partial && i == active && chapter.href != null
          ? await input?.positionsFor(chapter)
          : null;
      if (!ref.mounted) return [];
      if (partial &&
          (i != active ||
              (titles.length == 1 && points == null) ||
              chapter.href == null)) {
        for (final title in titles) {
          result.add((
            progress: session.bookProgressAt(
              i,
              prepared[chapter.id]?[title.anchorId] ?? 0,
            ),
            title: title.title,
            chapterId: chapter.id,
            anchorId: title.anchorId,
          ));
        }
        continue;
      }
      final positions = partial
          ? points == null
                ? null
                : {for (final e in points.entries) e.key: e.value.fraction}
          : titles.every(
              (title) => title.anchorId == null || title.anchorId!.isEmpty,
            )
          ? const <String, double?>{}
          : prepared[chapter.id] != null &&
                titles.every(
                  (title) =>
                      title.anchorId == null ||
                      title.anchorId!.isEmpty ||
                      prepared[chapter.id]!.containsKey(title.anchorId),
                )
          ? prepared[chapter.id]
          : source == null || chapter.href == null
          ? null
          : await source.chapterTocPositions(
              i,
              titles
                  .map((title) => title.anchorId)
                  .whereType<String>()
                  .toList(),
            );
      final html = partial
          ? positions == null
                ? await input!.document(chapter.href!)
                : null
          : positions != null || source == null || chapter.href == null
          ? null
          : await traceTurnStep(
              'load toc-html chapter=$i',
              () => source.chapterDocument(i),
            );
      if (!ref.mounted) return [];
      final chapterEntries = await prepareChapterTocEntries(
        bookId: bookId,
        version: session.book.contentVersion,
        chapter: chapter,
        readContent: () => traceTurnStep(
          'load toc-content chapter=$i',
          () => repository.chapter(bookId, chapter, textOnly: true),
        ),
        titles: titles,
        isTxt: session.book.format == BookFormat.txt,
        html: html,
        preparedAnchorPositions: positions,
        preparedTitlePositions: headings[chapter.id],
      );
      if (!ref.mounted) return [];
      for (final entry in chapterEntries) {
        result.add((
          progress: session.bookProgressAt(i, entry.progress),
          title: entry.title,
          chapterId: entry.chapterId,
          anchorId: entry.anchorId,
        ));
      }
    }
    if (ordinal == null && !partial) {
      await repository.writeTocProgress(bookId, signature, result);
    }
    return result;
  } finally {
    await source?.close();
  }
}

Iterable<int> _pageTitleChapters(
  List<Chapter> chapters,
  Map<String, List<TocTitleRef>> names,
  bool noToc,
  int ordinal,
  bool includePrevious,
) {
  if (ordinal >= chapters.length) return const [];
  if (noToc) return [ordinal];
  if (names.containsKey(chapters[ordinal].id)) {
    if (includePrevious &&
        names[chapters[ordinal].id]!.first.anchorId?.isNotEmpty == true) {
      for (var i = ordinal - 1; i >= 0; i--) {
        if (names.containsKey(chapters[i].id)) return [i, ordinal];
      }
    }
    return [ordinal];
  }
  for (var i = ordinal - 1; i >= 0; i--) {
    if (names.containsKey(chapters[i].id)) return [i];
  }
  for (var i = ordinal + 1; i < chapters.length; i++) {
    if (names.containsKey(chapters[i].id)) return [i];
  }
  return const [];
}
