part of 'online_book.dart';

/// 将文件的准备进度发布为来源无关的书籍快照。阅读页销毁不影响其他订阅者。
class _BookSession
    implements
        ContentSession,
        BodyAnchorSource,
        ReadingOptionsReceiver,
        RevisedLinkSource {
  _BookSession(this.book);
  final OnlineBook book;
  final _changes = StreamController<ContentResult<ContentCatalog>>.broadcast(
    sync: true,
  );
  int _revision = 0;
  bool _pdfOriginal = false;
  bool _presented = false;
  Timer? _retry;
  Object? _failure;
  double _progress = 0;
  final _pulse = Stopwatch()..start();

  bool get _needsScan =>
      (book.entry.ext == '.txt' && book.textIndex?.complete != true) ||
      book.epub?.needsScan == true ||
      book.text?.kindle?.needsScan == true ||
      (book.pdf != null && !_pdfOriginal && !book._pdfIndex.complete);

  @override
  void configureReading({
    required bool pdfOriginal,
    required bool followBookDirection,
  }) {
    final source = book.epub;
    if (source != null && source.followBookDirection != followBookDirection) {
      source.followBookDirection = followBookDirection;
      for (var i = 0; i < math.min(6, book.count); i++) {
        book._bodies.remove((i, false));
        book._ready.remove(i);
      }
    }
    if (book.pdf == null || _pdfOriginal == pdfOriginal) return;
    _pdfOriginal = pdfOriginal;
    _notifyProgress();
    if (_presented && _needsScan) unawaited(prepareIndex());
  }

  // 字节、页数的更新不创建新章表，也不触发排版或清空目录。
  void _report(double fraction) {
    if (book._aborted ||
        book._invalid != null ||
        fraction <= _progress ||
        fraction >= 1) {
      return;
    }
    _progress = fraction.clamp(0.0, 0.999);
    if (_pulse.elapsedMilliseconds < 65 && _progress < .999) return;
    _pulse.reset();
    _notifyProgress();
  }

  void _notifyProgress() {
    if (_changes.isClosed || _current == null || book._aborted) return;
    _current = current.withScan(
      _needsScan ? _progress : null,
      retry: _needsScan && _failure != null,
    );
    _changes.add(_current!);
  }

  ContentResult<ContentCatalog>? _current;
  @override
  ContentResult<ContentCatalog> get current => _current ??= _snapshot();
  ContentResult<ContentCatalog> _snapshot() {
    final txt = book.textIndex;
    final loaded = txt?.source?.sourceBytes ?? 0;
    final total = book.entry.size;
    final chapters = book.chapters;
    final progress = book.entry.ext == '.txt' && txt?.complete != true;
    final regrouping = book.text?.kindle?.needsScan == true;
    final known = chapters.fold<int>(0, (s, c) => s + c.textLength);
    final estimate = progress && total != null && loaded > 0
        ? math.max(known + 1, (known * total / loaded).ceil())
        : known;
    final error =
        book.validationError ??
        book.textIndexError ??
        (regrouping ? _failure : null);
    return ContentResult(
      ContentCatalog(chapters, book.toc, estimatedLength: estimate),
      version: book._file?.version ?? book.id,
      revision: ++_revision,
      covered: progress ? loaded : total ?? 0,
      scanProgress: _needsScan ? _progress : null,
      canRetryScan:
          _needsScan && _failure != null && book.validationError == null,
      stableCount: regrouping
          ? 0
          : !progress
          ? chapters.length
          : txt?.confirmed == true
          ? math.max(0, chapters.length - 1)
          : 0,
      total: total,
      error: error,
      phase: book.validationError != null
          ? ContentPhase.invalidated
          : error != null
          ? ContentPhase.failed
          : progress || regrouping
          ? ContentPhase.preparing
          : ContentPhase.ready,
    );
  }

  void changed() {
    if (_changes.isClosed) return;
    _current = _snapshot();
    _changes.add(_current!);
    if (_presented) book._recordIndex();
  }

  @override
  Stream<ContentResult<ContentCatalog>> watch() => Stream.multi((out) {
    final sub = _changes.stream.listen(out.addSync, onDone: out.closeSync);
    out.onCancel = sub.cancel;
    out.add(current);
  });

  @override
  Future<void> prepareIndex() => book.prepareIndex();
  @override
  Future<void> indexed() async {
    if (!_needsScan && current.complete) return;
    await prepareIndex();
    if (current.error ?? _failure case final e?) throw e;
  }

  @override
  void presented() {
    CloudOpeningTrace.presented();
    if (!_presented && _needsScan) unawaited(prepareIndex());
    _presented = true;
    book._recordIndex();
  }

  @override
  void visible(int ordinal) => book.visible(ordinal);
  @override
  bool available(int ordinal) {
    if (ordinal < 0 || ordinal >= book.chapters.length) return false;
    if (book.textIndex != null && book._text != null) {
      return book._text!.available(book.chapters[ordinal]);
    }
    return book._ready.contains(ordinal) ||
        book._smallFiles.containsKey(
          'res/${pictureAsset(book.chapters[ordinal].id)}',
        );
  }

  @override
  bool get hasAnchorIndex => false;
  @override
  int? get selected => book.selected;
  @override
  int? get previous {
    if (book.entry.ext == '.txt') return null;
    final kindle = book.text?.kindle;
    if (kindle?.indexedChapters != null) {
      // 旧界面只存了临时分段序号，不能用截断后的旧号查正式章表。
      final legacy = book.state['chapter'];
      if (legacy is int && legacy >= 0) return kindle!.ordinal('k$legacy.html');
      return null;
    }
    return book.chapter;
  }

  @override
  Future<String?> document(String path) => book.linkDocument(path);
  @override
  String? revisedLinkChapter(String previousId, String fragment) =>
      book.text?.kindle?.revisedLinkChapter(previousId, fragment);

  @override
  Future<Map<String, BodyAnchor>?> bodyAnchors(
    Chapter chapter, {
    String? fragment,
  }) async {
    final epub = book.epub;
    if (epub != null &&
        chapter.href != null &&
        !RemoteEntry(chapter.href!).image) {
      return book._during(() async {
        final i = chapter.ordinal;
        epub.register(i, fragment);
        // 锚点转换只需要图片清单。先读取展示正文会提前准备整章插图。
        return epub.pointsFor(i);
      });
    }
    final source = book.text?.kindle;
    if (source == null || chapter.href == null) return null;
    return book._during(() async {
      // 目标边界、正文和迟到的锚点可能分别等待文件。若任一步恰好
      // 跨过分段交接，就按同一份原始链接在新章表重新解析。
      final previous = source.indexedChapters;
      final path = chapter.href!;
      final i = fragment == null
          ? source.ordinal(path) ?? chapter.ordinal
          : source.ordinal(await source.target(path, fragment)) ??
                chapter.ordinal;
      if (!identical(previous, source.indexedChapters)) {
        return bodyAnchors(chapter, fragment: fragment);
      }
      if (i < 0 ||
          i >= book.chapters.length ||
          (fragment == null && book.chapters[i].id != chapter.id)) {
        return null;
      }
      await book.body(i, textOnly: true);
      if (!identical(previous, source.indexedChapters)) {
        return bodyAnchors(chapter, fragment: fragment);
      }
      final points = await source.pointsFor(i);
      if (!identical(previous, source.indexedChapters)) {
        return bodyAnchors(chapter, fragment: fragment);
      }
      return points;
    });
  }

  @override
  Future<Locator?> resolve(Locator position) async {
    final text = book._text;
    if (text == null) return position;
    if (text.kindle case final kindle?) {
      return book._during(
        () => kindle.resolveLocator(
          position,
          load: (i) => book.body(i, textOnly: true),
        ),
      );
    }
    bool covered() {
      if (current.complete) return true;
      final prefix = SessionText.prefixId.firstMatch(position.chapterId);
      final partial = book.chapters.length == 1
          ? SessionText.prefixId.firstMatch(book.chapters.first.id)
          : null;
      final base = partial == null ? 0 : int.parse(partial[1]!);
      if (prefix != null && int.parse(prefix[1]!) < base) return false;
      if (prefix != null) return current.covered >= int.parse(prefix[2]!);
      final target = RegExp(r'^txt-(\d+)$').firstMatch(position.chapterId);
      if (target != null) {
        return int.parse(target[1]!) * SessionText.step >= base &&
            current.covered >=
                math.min(
                  text.file.length,
                  (int.parse(target[1]!) + 1) * SessionText.step,
                );
      }
      return book.chapters.any((c) => c.id == position.chapterId);
    }

    if (!covered() &&
        book._visible == null &&
        book._indexing == null &&
        await text.focusOn(position)) {
      book.publishIndex();
    }
    if (!covered()) {
      // 只等旧坐标所在范围，不能把没扫描到的位置当成第一章保存。
      final wait = watch().firstWhere(
        (s) => covered() || s.phase != ContentPhase.preparing,
      );
      unawaited(prepareIndex());
      await wait;
      if (!covered()) return null;
    }
    return text.resolve(position);
  }
}
