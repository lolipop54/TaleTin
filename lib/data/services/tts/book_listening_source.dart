import '../../../domain/models/book.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/locator.dart';
import '../../../domain/models/speech_unit.dart';
import '../../../domain/repositories/book_repository.dart';
import '../../../domain/repositories/chapter_content_repository.dart';
import '../../../domain/services/listening_source.dart';
import '../../../domain/services/logical_chapter_index.dart';
import '../../../engine/normalization/locator_mapper.dart';
import '../../../engine/normalization/speech_unit_builder.dart';
import '../epub_source_repository.dart';
import 'listening_chapter_targets.dart';
import 'listening_source_worker.dart';

/// 与阅读器复用仓库；每个会话只保留当前文件的语音索引。
class BookListeningSource implements ListeningSource {
  BookListeningSource({
    required this.books,
    required this.contents,
    this.originals,
  });
  final BookRepository books;
  final ChapterContentRepository contents;
  final EpubSourceRepository? originals;

  @override
  Future<ListeningBook> open(String bookId, int contentVersion) async {
    final book = await books.findById(bookId);
    if (book == null ||
        book.status != BookStatus.active ||
        book.contentVersion != contentVersion) {
      throw StateError('书籍或正文版本已变化，请重新打开');
    }
    final lease = await contents.acquireBook(book);
    try {
      final session = contents.session(book.id);
      final loaded = await contents.toc(bookId, contentVersion);
      final toc = session?.current.value?.toc ?? loaded;
      final chapters =
          session?.current.value?.chapters ?? await books.chaptersOf(bookId);
      final entries = LogicalChapterIndex.build(
        bookChapters: chapters,
        toc: toc,
      ).chapters.toList();
      {
        final order = {for (final (i, file) in chapters.indexed) file.id: i};
        // 同一文件内按目录的原始出现顺序，首次读取后再按真实锚点校正。
        final grouped = <int, List<LogicalChapter>>{};
        for (final entry in entries) {
          (grouped[order[entry.chapterId] ?? -1] ??= []).add(entry);
        }
        entries
          ..clear()
          ..addAll((grouped.keys.toList()..sort()).expand((i) => grouped[i]!));
      }
      return RepositoryListeningBook(
        bookId: bookId,
        version: contentVersion,
        title: book.title,
        files: chapters,
        contents: contents,
        entries: entries,
        originals: originals,
        lease: lease,
        session: session,
      );
    } catch (_) {
      await lease?.release();
      rethrow;
    }
  }
}

class RepositoryListeningBook
    implements ListeningBook, UpdatingListeningChapters {
  RepositoryListeningBook({
    required this.bookId,
    required this.version,
    required this.title,
    required this.files,
    required this.contents,
    List<LogicalChapter>? entries,
    this.lease,
    this.session,
    this.originals,
  }) : _entries =
           entries ??
           [
             for (final file in files)
               LogicalChapter(
                 id: file.id,
                 title: file.title,
                 chapterId: file.id,
               ),
           ];

  final String bookId;
  final int version;
  @override
  final String title;
  List<Chapter> files;
  final ChapterContentRepository contents;
  final EpubSourceRepository? originals;
  final ContentLease? lease;
  final ContentSession? session;
  late int _revision = session?.current.revision ?? 0;
  List<LogicalChapter> _entries;
  late var _order = {for (final (i, file) in files.indexed) file.id: i};

  @override
  String? chapterIdAt(Locator locator) {
    _checkIndex();
    if (session == null) return null;
    final matches = _entries.where((e) => e.chapterId == locator.chapterId);
    return matches.length == 1 ? matches.first.id : null;
  }

  @override
  bool get scanningChapters => session?.current.phase == ContentPhase.preparing;

  void _checkIndex() {
    final snapshot = session?.current;
    final catalog = snapshot?.value;
    if (snapshot == null ||
        catalog == null ||
        (_revision == snapshot.revision &&
            identical(files, catalog.chapters))) {
      return;
    }
    _revision = snapshot.revision;
    if (identical(files, catalog.chapters)) return;
    files = catalog.chapters;
    _order = {for (final c in files) c.id: c.ordinal};
    _entries = LogicalChapterIndex.build(
      bookChapters: files,
      toc: catalog.toc,
    ).chapters.toList();
    _targets.clear();
    _index = null;
  }

  final _targets = <String, Future<List<ListeningTarget>>>{};
  List<SpeechUnit>? _index;
  ChapterContent? _content;
  int? _maxLength;
  // 标题与首段可能使用同一位置。仅给本次返回的 next 记下单元下标，
  // 避免换窗口重读标题；用户新定位仍按真实正文位置找起点，不写入数据库。
  Expando<int> _continuations = Expando<int>();
  bool _closed = false;

  @override
  List<LogicalChapter> get chapters {
    _checkIndex();
    return List.unmodifiable(_entries);
  }

  LocatorMapper mapper(String chapterId) => LocatorMapper(
    bookId: bookId,
    contentVersion: version,
    chapterId: chapterId,
  );

  @override
  Future<Locator> chapterStart(String logicalChapterId) async {
    _checkIndex();
    final entry = _entries.firstWhere((entry) => entry.id == logicalChapterId);
    var file = files.firstWhere((file) => file.id == entry.chapterId);
    final fragment = entry.fragment;
    if (fragment != null && !fragment.startsWith('gt-txt:')) {
      final points = await contents.chapterAnchors(bookId, file, {fragment});
      final point = points?[fragment];
      if (point != null) {
        _checkIndex();
        file = files.firstWhere((f) => f.id == point.chapterId);
        final body = await contents.chapter(bookId, file, textOnly: true);
        final block = body.blocks.firstWhere((b) => b.id == point.blockId);
        return mapper(file.id).at(block, point.offset);
      }
    }
    final content = await contents.chapter(bookId, file, textOnly: true);
    final targets = await _targetsFor(file, content);
    return targets.firstWhere((t) => t.chapter.id == logicalChapterId).start;
  }

  Future<List<ListeningTarget>> _targetsFor(
    Chapter file,
    ChapterContent content,
  ) => _targets.putIfAbsent(file.id, () async {
    _checkIndex();
    final original = files;
    final entries = _entries.where((e) => e.chapterId == file.id).toList();
    final fragments = entries
        .map((e) => e.fragment)
        .whereType<String>()
        .where((key) => !key.startsWith('gt-txt:'))
        .toSet();
    final needsHtml = fragments.isNotEmpty;
    final points = needsHtml
        ? await contents.chapterAnchors(bookId, file, fragments)
        : null;
    final targets = await loadListeningTargets(
      bookId: bookId,
      version: version,
      files: files,
      file: file,
      content: content,
      entries: entries,
      originals: originals,
      points: points,
      preparedHtml:
          needsHtml &&
              (points == null || !fragments.every(points.containsKey)) &&
              file.href != null
          ? await session?.document(file.href!)
          : null,
    );
    if (!_closed && entries.isNotEmpty && identical(files, original)) {
      final first = _entries.indexWhere((e) => e.chapterId == file.id);
      _entries.removeWhere((e) => e.chapterId == file.id);
      _entries.insertAll(
        first,
        uniqueListeningTargets(targets).map((t) => t.chapter),
      );
    }
    return targets;
  });

  /// 后台扫描可能在读取或切句时替换临时章节。只重取被替换的那一章，
  /// 追加无关章节不打断当前句，也不从首句重播。
  bool _wasReplaced(Chapter original) {
    if (session == null) return false;
    _checkIndex();
    final at = _order[original.id];
    return at == null ||
        files[at].textLength != original.textLength ||
        at != original.ordinal;
  }

  @override
  Future<SpeechWindow> window(
    Locator from, {
    required bool sentenceStart,
    required int maxLength,
  }) async {
    if (_closed) throw StateError('听书正文会话已关闭');
    final input = session;
    _checkIndex();
    if (input != null) {
      if (input.current.phase == ContentPhase.invalidated) {
        throw input.current.error!;
      }
      if (!_order.containsKey(from.chapterId)) {
        final mapped = await input.resolve(from);
        if (mapped == null) throw StateError('没有找到听书位置');
        from = mapped;
      }
    }
    _checkIndex();
    final fileIndex = _order[from.chapterId] ?? -1;
    if (fileIndex < 0) throw StateError('听书位置不属于这本书');
    final file = files[fileIndex];
    var index = _index;
    var content = _content;
    if (content?.chapterId != file.id ||
        _maxLength != maxLength ||
        index == null) {
      content = await contents.chapter(bookId, file, textOnly: true);
      if (_wasReplaced(file)) {
        return window(from, sentenceStart: sentenceStart, maxLength: maxLength);
      }
      final targets = uniqueListeningTargets(await _targetsFor(file, content));
      if (_wasReplaced(file)) {
        return window(from, sentenceStart: sentenceStart, maxLength: maxLength);
      }
      var initialId = _entries.first.id;
      for (final entry in _entries) {
        if ((_order[entry.chapterId] ?? -1) >= fileIndex) {
          break;
        }
        initialId = entry.id;
      }
      // 大部头单文件切句不阻塞播放命令；过期结果由控制器的 epoch 丢弃。
      index = await buildListeningUnits(
        bookId: bookId,
        version: version,
        content: content,
        targets: targets,
        initialChapterId: initialId,
        maxLength: maxLength,
        includeTitles: true,
      );
      if (_wasReplaced(file)) {
        return window(from, sentenceStart: sentenceStart, maxLength: maxLength);
      }
      if (!_closed) {
        _index = index;
        _content = content;
        _maxLength = maxLength;
        _continuations = Expando<int>();
      }
    }
    final blocks = content!.blocks;
    final ready = index;
    final blockOrder = {for (final (i, block) in blocks.indexed) block.id: i};
    final order = blocks.indexWhere((block) => block.id == from.blockId);
    if (order < 0 && blocks.isNotEmpty && from.blockId.isNotEmpty) {
      throw StateError('听书位置已失效');
    }
    var start =
        _continuations[from] ??
        ready.indexWhere((unit) {
          final unitOrder = blockOrder[unit.startLocator.blockId]!;
          return unitOrder > order ||
              (unitOrder == order &&
                  (unit.endLocator.utf16Offset > from.utf16Offset ||
                      (unit.isChapterTitle &&
                          unit.startLocator.utf16Offset == from.utf16Offset)));
        });
    if (start < 0) start = ready.length;
    if (sentenceStart) {
      while (start > 0 &&
          start < ready.length &&
          ready[start - 1].sentenceId == ready[start].sentenceId) {
        start--;
      }
    }
    final units = ready.sublist(
      start,
      (start + kSpeechUnitWindow).clamp(0, ready.length),
    );
    final after = start + units.length;
    // 最后一章还在增长，不能把当前扫描边界当成播放结束。
    if (after == ready.length &&
        fileIndex + 1 == files.length &&
        input != null &&
        !input.current.endConfirmed) {
      while (!_closed &&
          input.current.phase == ContentPhase.preparing &&
          fileIndex + 1 == files.length &&
          file.textLength == files[fileIndex].textLength) {
        await input.advance(input.current.revision);
        _checkIndex();
      }
      if (input.current.error case final e?) throw e;
      _checkIndex();
      if (fileIndex >= files.length ||
          files[fileIndex].id != file.id ||
          files[fileIndex].textLength != file.textLength) {
        return window(from, sentenceStart: sentenceStart, maxLength: maxLength);
      }
    }
    final next = after < ready.length
        ? ready[after].startLocator.copyWith()
        : fileIndex + 1 < files.length
        ? mapper(files[fileIndex + 1].id).chapterStart(const [])
        : null;
    if (next != null && after < ready.length) _continuations[next] = after;
    return SpeechWindow(units, next);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _index = null;
    _content = null;
    _continuations = Expando<int>();
    _targets.clear();
    await lease?.release();
  }
}
