part of 'chapter_content_worker.dart';

extension PublicationWorkerRequests on ChapterContentWorker {
  Future<Map<String, BodyAnchor>?> bodyAnchors(
    String bookId,
    Chapter chapter,
    Set<String> keys,
  ) async =>
      await _request('bodyAnchors', (bookId, chapter, keys))
          as Map<String, BodyAnchor>?;

  Future<List<SpreadChapterStart>?> indexedSpreadStarts(
    String bookId,
    Chapter chapter,
  ) async =>
      await _request('indexedSpreadStarts', (bookId, chapter))
          as List<SpreadChapterStart>?;

  Future<PublicationSectionPlan?> publicationPlan(
    String bookId,
    Chapter chapter, {
    bool prioritizeLayout = false,
  }) async =>
      await _request('publicationPlan', (bookId, chapter, prioritizeLayout))
          as PublicationSectionPlan?;

  Future<ChapterContent> publicationSection(
    String bookId,
    Chapter chapter,
    int section, {
    bool prioritizeLayout = false,
    bool countOnly = false,
  }) async => await _request('publicationSection', (
    bookId,
    chapter,
    section,
    prioritizeLayout,
    countOnly,
  )) as ChapterContent;

  Future<bool> savePublicationDraft(String bookId, Chapter chapter) async =>
      await _request('savePublicationDraft', (bookId, chapter)) as bool;
}
