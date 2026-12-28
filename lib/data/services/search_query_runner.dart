import '../../domain/models/book_search.dart';
import '../../domain/models/book_document.dart';
import '../../domain/services/publication_file.dart';
import '../../domain/repositories/chapter_content_repository.dart';
import '../../engine/search/search_text.dart';
import 'search_file_worker.dart';
import 'book_search_source.dart';

/// 后台逐章直接查正文并边查边发布，不读取或建立磁盘搜索索引。
class SearchQueryRunner {
  const SearchQueryRunner(this.source);
  final BookSearchSource source;

  Stream<BookSearchUpdate> run(
    String bookId,
    String query, {
    BookSearchCursor? after,
    int limit = 50,
    required SearchCancellation cancellation,
  }) async* {
    final needle = normalizeSearchQuery(query);
    if (needle.isEmpty || cancellation.cancelled) {
      yield const BookSearchUpdate(BookSearchPage([], null), 0, 0, true);
      return;
    }
    final record = await source.books.findById(bookId);
    final lease = record == null
        ? null
        : await source.contents.acquireBook(record);
    try {
      yield* _scan(bookId, needle, after, limit, cancellation);
    } finally {
      await lease?.release();
    }
  }

  Stream<BookSearchUpdate> _scan(
    String bookId,
    String needle,
    BookSearchCursor? after,
    int limit,
    SearchCancellation cancellation,
  ) async* {
    final (book, initial, revision) = await source.snapshot(bookId);
    var chapters = initial;
    final session = source.contents.session(bookId);
    final epoch = source.generation(bookId);
    final hits = <BookSearchHit>[];
    // 只提前取下一段已确认的正文，与当前章的匹配计算重叠。不给首页加预读。
    Future<ChapterContent>? ahead;
    Future<ChapterContent> read(Chapter c) => withReadPriority(
      ReadPriority.indexing,
      () => source.contents.chapter(bookId, c, textOnly: true),
    );
    final pulse = Stopwatch()..start();
    if (epoch != source.generation(bookId)) throw StateError('正文已经变化，请重新搜索');
    yield BookSearchUpdate(
      BookSearchPage([], after),
      0,
      chapters.length,
      false,
    );
    for (
      var ordinal = after?.chapter ?? 0;
      !cancellation.cancelled;
      ordinal++
    ) {
      final snapshot = session?.current;
      if (snapshot?.error case final error?) throw error;
      chapters = snapshot?.value?.chapters ?? chapters;
      if (session != null &&
          snapshot != null &&
          !snapshot.complete &&
          ordinal >= snapshot.stableCount) {
        await session.advance(
          snapshot.revision,
          cancelled: cancellation.whenCancelled,
        );
        ordinal--;
        continue;
      }
      if (ordinal >= chapters.length) break;
      final chapter = chapters[ordinal];
      final matches = await source.work(bookId, () async {
        if (cancellation.cancelled) return <({BookSearchHit hit, int at})>[];
        final content = await (ahead ?? read(chapter));
        ahead = null;
        if (cancellation.cancelled) return <({BookSearchHit hit, int at})>[];
        final next = ordinal + 1;
        if (snapshot != null &&
            next < snapshot.stableCount &&
            next < chapters.length) {
          ahead = read(chapters[next])..ignore();
        }
        final current = session?.current.value?.chapters;
        final title =
            current != null &&
                ordinal < current.length &&
                current[ordinal].id == chapter.id
            ? current[ordinal].title
            : chapter.title;
        return searchFileChapter(
          source.contents.chapterAbsolutePath(bookId, chapter),
          title,
          bookId,
          book.contentVersion,
          needle,
          ordinal == after?.chapter ? after!.offset : 0,
          limit - hits.length + 1,
          '$revision:$epoch',
          content: content,
        );
      });
      if (cancellation.cancelled) return;
      if (epoch != source.generation(bookId)) throw StateError('正文已经变化，请重新搜索');
      BookSearchCursor? next;
      for (final match in matches) {
        if (hits.length == limit) {
          next = BookSearchCursor(ordinal, match.at);
          break;
        }
        hits.add(match.hit);
      }
      final nextChapter = ordinal + 1;
      next ??= nextChapter < chapters.length
          ? BookSearchCursor(nextChapter, 0)
          : null;
      final finished =
          hits.length == limit ||
          (ordinal == chapters.length - 1 && snapshot?.complete != false);
      if (finished &&
          ((await source.snapshot(bookId)).$3 != revision ||
              epoch != source.generation(bookId))) {
        throw StateError('正文已经变化，请重新搜索');
      }
      // 无匹配时最多每 50ms 报进度；新命中始终立即发布，不等凑满 50 条。
      if (finished ||
          matches.isNotEmpty &&
              (hits.length == matches.length ||
                  pulse.elapsedMilliseconds >= 32) ||
          pulse.elapsedMilliseconds >= 50) {
        yield BookSearchUpdate(
          BookSearchPage(List.unmodifiable(hits), next),
          next == null
              ? chapters.length
              : next.chapter == ordinal
              ? ordinal
              : nextChapter,
          chapters.length,
          finished,
        );
        pulse.reset();
      }
      if (finished) return;
    }
    if (!cancellation.cancelled) {
      if ((await source.snapshot(bookId)).$3 != revision ||
          epoch != source.generation(bookId)) {
        throw StateError('正文已经变化，请重新搜索');
      }
      yield BookSearchUpdate(
        BookSearchPage(List.unmodifiable(hits), null),
        chapters.length,
        chapters.length,
        true,
      );
    }
  }
}
