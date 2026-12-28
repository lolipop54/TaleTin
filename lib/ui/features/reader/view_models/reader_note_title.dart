import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../domain/models/book_document.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/services/toc_entry_index.dart';
import '../../../../domain/repositories/chapter_content_repository.dart';
import '../../../../engine/normalization/text_anchor.dart';
import 'reader_session_view_model.dart';

/// 按章分组，长书不为每个命中重新遍历全书目录。没有单列的续段沿用前一项。
class _TitleIndex {
  _TitleIndex(this.session, List<TocProgressEntry> entries) {
    for (final e in entries) {
      (byFile[e.chapterId] ??= []).add(e);
    }
    String? previous;
    for (final (i, c) in session.chapters.indexed) {
      ordinal[c.id] = i;
      final own = byFile[c.id];
      fallback[c.id] =
          own?.first.title ?? (c.title == '目录' ? c.title : previous ?? c.title);
      if (own != null) previous = own.last.title;
    }
  }
  final ReaderSession session;
  final ordinal = <String, int>{};
  final fallback = <String, String>{};
  final byFile = <String, List<TocProgressEntry>>{};
}

final _index = Provider.autoDispose.family<_TitleIndex?, String>((ref, id) {
  final chapters = ref.watch(
    readerSessionProvider(id).select((s) => s.value?.chapters),
  );
  if (chapters == null) return null;
  final entries = ref.watch(progressTitlesProvider(id).select((s) => s.value));
  return _TitleIndex(
    ref.read(readerSessionProvider(id)).requireValue,
    entries ?? const [],
  );
});

// 同一文件多个标题，或首个标题之前仍有上章文字时，按可见命中精确定位。
bool _needsPosition(
  List<TocProgressEntry>? entries,
  ChapterContentRepository repository,
  String id,
) =>
    entries != null &&
    (entries.length > 1 ||
        entries.firstOrNull?.anchorId?.isNotEmpty == true &&
            repository.session(id)?.hasAnchorIndex == false);

final _file = FutureProvider.autoDispose
    .family<(ChapterContent, List<TocProgressEntry>)?, (String, int)>((
      ref,
      key,
    ) async {
      final (id, i) = key;
      final chapter = ref.watch(
        readerSessionProvider(id)
            .select((s) => s.value?.chapters.elementAtOrNull(i)),
      );
      // 旧分段被合并时，原来的行号可能已经不在目录中。
      if (chapter == null) return null;
      final entries = ref.watch(pageProgressTitlesProvider(key).future);
      final repo = ref.read(chapterContentRepositoryProvider);
      final content = await repo.chapter(id, chapter, textOnly: true);
      final titles = await entries;
      final first = titles.indexWhere((e) => e.chapterId == chapter.id);
      final own = <TocProgressEntry>[
        if (first > 0 &&
            titles[first].anchorId?.isNotEmpty == true &&
            repo.session(id)?.hasAnchorIndex == false)
          titles[first - 1],
        for (final e in titles)
          if (e.chapterId == chapter.id) e,
      ];
      return (content, own);
    });

String _at(
  ReaderSession s,
  int i,
  Locator start,
  ChapterContent content,
  List<TocProgressEntry> entries,
) {
  final fraction = fractionOfLocator(
    content: content,
    bookId: start.bookId,
    contentVersion: start.contentVersion,
    chapterId: start.chapterId,
    locator: start,
  );
  return entries[tocEntryIndexAt(
        entries,
        position: s.bookProgressAt(i, fraction),
        chapterId: start.chapterId,
        allowAnchorTolerance: false,
      )]
      .title;
}

final locationTitleProvider = Provider.autoDispose.family<String?, Locator>((
  ref,
  loc,
) {
  final index = ref.watch(_index(loc.bookId));
  final i = index?.ordinal[loc.chapterId];
  if (index == null ||
      i == null ||
      index.session.book.contentVersion != loc.contentVersion) {
    return null;
  }
  if (_needsPosition(
    index.byFile[loc.chapterId],
    ref.read(chapterContentRepositoryProvider),
    loc.bookId,
  )) {
    final data = ref.watch(_file((loc.bookId, i))).value;
    if (data != null && data.$2.isNotEmpty) {
      return _at(index.session, i, loc, data.$1, data.$2);
    }
  }
  return index.fallback[loc.chapterId];
});

/// 想法也可能来自双页右侧或滚动缓冲区，不能直接借用当前页标题。
Future<String> readerNoteTitle(
  WidgetRef ref,
  String bookId,
  Locator start, {
  String fallback = '',
  ChapterContent? fullContent,
}) async {
  final session = ref.read(readerSessionProvider(bookId)).value;
  if (session == null || session.book.contentVersion != start.contentVersion) {
    return fallback;
  }
  final index = session.chapters.indexWhere(
    (chapter) => chapter.id == start.chapterId,
  );
  if (index < 0) return fallback;
  final chapter = session.chapters[index];
  final repository = ref.read(chapterContentRepositoryProvider);
  final titles = await ref.read(
    pageProgressTitlesProvider((bookId, index)).future,
  );
  if (titles.isEmpty) return chapter.title;
  final position = session.bookProgressAt(index, 0);
  if (_needsPosition(
    titles.where((entry) => entry.chapterId == chapter.id).toList(),
    repository,
    bookId,
  )) {
    final content =
        fullContent ??
        await repository.chapter(bookId, chapter, textOnly: true);
    return _at(session, index, start, content, titles);
  }
  return titles[tocEntryIndexAt(
        titles,
        position: position,
        chapterId: chapter.id,
        allowAnchorTolerance: false,
      )]
      .title;
}
