part of 'chapter_content_worker.dart';

String _longTxtDigest(IndexedChapterReader reader, Chapter chapter) =>
    'txt-source-v$kContentVersion:${reader.signature}:${chapter.id}';

Future<Map<String, List<TxtTocSection>>> _scanTxtSections(
  (String, String, String?, String, SourceContentIndex, List<Chapter>) input,
) => Isolate.run(() async {
  final (bookDirectory, directory, cacheRoot, cacheEpoch, index, chapters) =
      input;
  final reader = IndexedChapterReader.open(
    bookDirectory,
    directory,
    cacheRoot: cacheRoot,
    cacheEpoch: cacheEpoch,
    preparedIndex: (kContentVersion, index),
  );
  try {
    return {
      for (final chapter in chapters)
        chapter.id: IndexedChapterReader.txtTocOfStarts(
          await reader.loadTxtSectionStarts(chapter),
        ),
    };
  } finally {
    await reader.close();
  }
});

// 一次性后台任务退出时可以转交整个正文对象，避免复制几十万个段落与行内文字对象。
Future<ChapterContent> _readLongTxt(
  String libraryRoot,
  String bookId,
  Chapter chapter,
  String digest,
) => Isolate.run(
  () => traceReaderWork('content.long_txt_read', () async {
    IndexedChapterReader? reader;
    try {
      final bookDirectory = p.join(libraryRoot, bookId);
      reader = IndexedChapterReader.open(
        bookDirectory,
        p.join(bookDirectory, p.dirname(chapter.contentPath)),
      );
      if (reader.index.format != 'txt' ||
          _longTxtDigest(reader, chapter) != digest) {
        throw const ContentFailure(
          ContentErrorCode.sourceChanged,
          '正文索引在读取期间改变',
        );
      }
      await reader.verifySource();
      return await reader.readTxt(chapter);
    } on ContentFailure {
      rethrow;
    } catch (error) {
      throw ContentFailure(ContentErrorCode.corrupted, '$error');
    } finally {
      await reader?.close();
    }
  }, {'chapter': chapter.ordinal}),
);
