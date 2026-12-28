part of 'reader_session_view_model.dart';

/// 只避让已经请求的画面。切后台或窗口暂停时也不能让排版无限等待。
Future<void> _yieldFrame() {
  final binding = SchedulerBinding.instance;
  if (binding.framesEnabled && binding.hasScheduledFrame) {
    return binding.endOfFrame.timeout(
      const Duration(milliseconds: 16),
      onTimeout: () {},
    );
  }
  return Future<void>.delayed(Duration.zero);
}

Future<void> _pauseAdjacent({required bool inParagraph}) =>
    inParagraph ? _yieldFrame() : Future<void>.delayed(Duration.zero);

typedef _NeighborKey = (
  int,
  String,
  String, {
  (int, String)? text,
  bool atEnd,
  bool full,
  bool probe,
});

extension _NeighborPreparation on _ReaderLayoutCoordinator {
  /// 预取下一章：让章末翻页不需要等待排版（界面上的「下一章首页」也用它）
  void _prefetchNext(int chapterIndex, LayoutOptions options) {
    final session = _visibleSession;
    if (session == null) return;
    final nextIndex = chapterIndex + 1;
    traceTurn('prefetch next requested chapter=$nextIndex');
    if (nextIndex >= session.chapters.length) {
      _nextChapterLayout = null;
      return;
    }
    if (!_canPrefetchChapter(session, nextIndex)) return;
    final signature = options.layoutSignature;
    final version = _tokenVersion;
    unawaited(() async {
      try {
        final layout = await _prepareNeighborChapter(
          session,
          nextIndex,
          options,
          pauseNeighbor: _singlePublication(session) ? _pauseAdjacent : null,
        );
        // 参数或书变了就丢弃这份预取
        final latest = _visibleSession;
        if (_tokenVersion != version ||
            latest == null ||
            latest.viewportSignature != signature ||
            latest.chapterIndex != chapterIndex) {
          return;
        }
        _nextChapterLayout = layout;
        traceTurn(
          'prefetch next ready chapter=$nextIndex pages=${layout.pageCount}',
        );
        // 通知一次界面：下一章的首页可以参与翻页过渡了（prefetch 不在 state 里，
        // 但拖动过渡要用到它）
        final current = _visibleSession;
        if (current != null) _notifyNeighbor(current);
      } on LayoutCancelled {
        // 参数变化导致作废，忽略
      } on Object catch (error) {
        if (_sessionRef.mounted && isSourceChange(error)) {
          _sessionRef
              .read(readerSourceChangeProvider(bookId).notifier)
              .markChanged();
        }
        // 预取失败不影响当前阅读，真正翻页时会再试一次
      }
    }());
  }

  /// 预取上一章：章首往回拖动时能直接滑出上一章的最后一页。
  ///
  /// 跨章往回翻时上一章刚排过，通常直接命中排版缓存，代价可以忽略；
  /// 从目录跳到中间某章时则要排一次完整的上一章，和下一章预取同量级。
  void _prefetchPrevious(
    int chapterIndex,
    LayoutOptions options, {
    bool nearStart = false,
  }) {
    final session = _visibleSession;
    if (session == null) return;
    // 双列自行准备相邻页；直接跳进多页章时不提前排完整个前章。
    if (options.settings.spreadEnabled) return;
    final previousIndex = chapterIndex - 1;
    traceTurn('prefetch previous requested chapter=$previousIndex');
    if (previousIndex < 0) {
      _previousChapterLayout = null;
      return;
    }
    if (!_canPrefetchChapter(session, previousIndex)) return;
    ChapterLayout? preparedPrevious() => _matchingChapterLayout(
      _previousChapterLayout,
      session,
      previousIndex,
      options,
    );
    if (preparedPrevious() case final previous?) {
      // 跳到第一页时已取到上一章。若它只有一页，下一次回翻仍需要更前一章。
      if (nearStart) {
        unawaited(
          _prepareBeforeSinglePage(session, previousIndex, previous, options),
        );
      }
      return;
    }
    final signature = options.layoutSignature;
    final version = _tokenVersion;
    unawaited(() async {
      try {
        // 横排单页的手势也请求末页，预取用同一个键，避免按整章再排一遍。
        final share = _singlePublication(session);
        final layout = await _prepareNeighborChapter(
          session,
          previousIndex,
          options,
          atEnd: true,
          full: !share && session.book.format != BookFormat.pdf,
          pauseNeighbor: share ? _pauseAdjacent : null,
        );
        // 参数或书变了就丢弃这份预取
        final latest = _visibleSession;
        if (_tokenVersion != version ||
            latest == null ||
            latest.viewportSignature != signature ||
            latest.chapterIndex != chapterIndex) {
          return;
        }
        // 手势可能已经准备了上一页；迟到的预取不能把动画的页片段换掉。
        if (preparedPrevious() != null) return;
        _previousChapterLayout = layout;
        if (share && nearStart) {
          unawaited(
            _prepareBeforeSinglePage(session, previousIndex, layout, options),
          );
        }
        traceTurn(
          'prefetch previous ready chapter=$previousIndex pages=${layout.pageCount}',
        );
        // 简化横排单页仍在章内时，上一页只来自本章。预取结果已经可用，
        // 无需重建拖动中的画面。期间若已回到章首，仍要通知界面接入上一章。
        final current = _visibleSession;
        if (current != null && (!share || current.pageIndex == 0)) {
          _notifyNeighbor(current);
        }
      } on LayoutCancelled {
        // 参数变化导致作废，忽略
      } on Object catch (error) {
        if (_sessionRef.mounted && isSourceChange(error)) {
          _sessionRef
              .read(readerSourceChangeProvider(bookId).notifier)
              .markChanged();
        }
        // 预取失败不影响当前阅读，真正翻页时会再排一次
      }
    }());
  }

  bool _singlePublication(ReaderSession session) =>
      _singleTextPage(session) && !session.layout!.rightToLeft;

  bool _singleTextPage(ReaderSession session) {
    final layout = session.layout;
    return layout != null &&
        !_mode.isOriginal &&
        !session.scrolling &&
        session.book.format.usesOriginalWebView &&
        !layout.options.settings.spreadEnabled &&
        !layout.content.isFixedImagePage;
  }

  // 同一章还有下一段时，先准备该段。竖排进入末段就按原节奏准备下一章。
  // 横排还要确认真正的章末，不能把暂时排好的五页当成整章。
  bool _waitForChapterEnd(ReaderSession session) {
    if (!_singleTextPage(session)) return false;
    final layout = session.layout!;
    return layout.hasLaterWindow ||
        (!layout.rightToLeft &&
            (!layout.isComplete || layout.pageCount - session.pageIndex > 5));
  }

  void _checkNextChapter(ReaderSession session) {
    if (!_waitingForChapterEnd ||
        session.layout == null ||
        _waitForChapterEnd(session)) {
      return;
    }
    _waitingForChapterEnd = false;
    _prefetchNext(session.chapterIndex, session.layout!.options);
  }

  /// 上一章只有一页时，连续回翻的第二下会立刻穿过去。最多多看一章，
  /// 不递归、不预读长章索引。只有已经排好的末页才能随这次回翻交接。
  Future<void> _prepareBeforeSinglePage(
    ReaderSession session,
    int previousIndex,
    ChapterLayout previous,
    LayoutOptions options,
  ) async {
    final index = previousIndex - 1;
    if (index < 0 ||
        !previous.isComplete ||
        previous.pageCount != 1 ||
        previous.paginatesInWindows ||
        !_canPrefetchChapter(session, index) ||
        _requestedBeforeSinglePage) {
      return;
    }
    _requestedBeforeSinglePage = true;
    // 穿过一页短章的准备期间，这一页本身也必须能立刻翻到。
    final releasePrevious = previous.task?.retainForDisplay();
    final version = _tokenVersion;
    try {
      // 两边同时准备时，先让直接相邻的下一章进入缓存。否则它刚排好、
      // 还没交给阅读页就可能被更远的预读挤掉，往前翻又得重排。
      final next = session.chapterIndex + 1;
      if (next < session.chapters.length && _nextChapterLayout == null) {
        final pending =
            _neighborPreparations[_neighborKey(session, next, options)];
        if (pending != null) {
          await pending;
          if (!_sessionRef.mounted || version != _tokenVersion) return;
        }
      }
      final older = await _prepareNeighborChapter(
        session,
        index,
        options,
        atEnd: true,
        pauseNeighbor: ({required inParagraph}) => _yieldFrame(),
      );
      if (_sessionRef.mounted &&
          version == _tokenVersion &&
          older.isComplete &&
          !older.paginatesInWindows &&
          older.pageCount > 0) {
        _beforeSinglePage = older;
      }
    } on LayoutCancelled {
      // 跳转或换版已经作废这次准备。
    } on Object catch (error) {
      if (_sessionRef.mounted && isSourceChange(error)) {
        _sessionRef
            .read(readerSourceChangeProvider(bookId).notifier)
            .markChanged();
      }
      // 和普通预取一样，真正翻到时仍可重新请求。
    } finally {
      releasePrevious?.call();
    }
  }

  _NeighborKey _neighborKey(
    ReaderSession session,
    int index,
    LayoutOptions options, {
    bool atEnd = false,
    bool full = false,
    bool probe = false,
  }) => (
    _tokenVersion,
    session.chapters[index].id,
    options.layoutSignature,
    text: session.book.format == BookFormat.txt
        ? (session.chapters[index].textLength, session.chapters[index].title)
        : null,
    atEnd: atEnd,
    full: full,
    probe: probe,
  );

  /// 预取和用户翻页同时请求同一邻章时，共用正文准备与排版任务。
  Future<ChapterLayout> _prepareNeighborChapter(
    ReaderSession session,
    int index,
    LayoutOptions options, {
    bool atEnd = false,
    bool full = false,
    bool probe = false,
    NeighborPause? pauseNeighbor,
  }) {
    final ref = _sessionRef;
    final version = _tokenVersion;
    // 预取和手势的分批节奏可以不同，但需要的是同一份结果，故不把节奏加入键。
    // 手动翻页会取消旧的进度跳转，邻章仍应为当前页面完成准备。
    final token = _neighborToken ??= LayoutToken(version);
    final key = _neighborKey(
      session,
      index,
      options,
      atEnd: atEnd,
      full: full,
      probe: probe,
    );
    return _neighborPreparations.putIfAbsent(key, () async {
      // 章节缓存按最近一次排版请求回收，刚翻过的页未必是最近排过的页。
      // 在创建邻章任务之前保护反向那一页，避免一改方向又得重新读。
      final opposite = atEnd ? _nextChapterLayout : _previousChapterLayout;
      final release = pauseNeighbor == null
          ? null
          : opposite?.task?.retainForDisplay();
      try {
        final bySection = await _layoutIndexedChapter(
          ref,
          bookId,
          session,
          index,
          options,
          atEnd: atEnd,
          targetFirst: probe,
          token: token,
        );
        if (!ref.mounted || _tokenVersion != version) {
          throw const LayoutCancelled(
            LayoutCancellationReason.requestSuperseded,
          );
        }
        if (bySection != null) return bySection;
        final chapter = session.chapters[index];
        final contents = ref.read(chapterContentRepositoryProvider);
        final txt = session.book.format == BookFormat.txt;
        final load = txt
            ? contents.chapterForProgressLayout
            : probe
            ? contents.chapterForSpreadProbe
            : contents.chapterForDisplay;
        final content = await load(bookId, chapter);
        if (!ref.mounted || _tokenVersion != version) {
          throw const LayoutCancelled(
            LayoutCancellationReason.requestSuperseded,
          );
        }
        final request = LayoutRequest(
          book: session.book,
          bookId: bookId,
          contentVersion: session.book.contentVersion,
          chapter: chapter,
          content: content,
          options: options,
          targetFirst: probe,
          pauseNeighbor: pauseNeighbor,
        );
        final engine = ref.read(readerEngineProvider);
        final layout =
            await (full && !(txt && chapter.textLength >= kLongTxtChapterLength)
                ? engine.layoutChapter(request, token: token)
                : engine.layoutWindow(request, atEnd: atEnd, token: token));
        if (!ref.mounted || _tokenVersion != version) {
          throw const LayoutCancelled(
            LayoutCancellationReason.requestSuperseded,
          );
        }
        _rememberNeighborBody(session, layout, content);
        return layout;
      } finally {
        release?.call();
        _neighborPreparations.remove(key);
      }
    });
  }
}

/// 连翻时只查已排好的页。手势仍在进行，不能为了准备图片提前换章或保存位置。
extension ReaderDragPreparation on ReaderSessionNotifier {
  SpreadPageRef? peekAfterLanding(
    ChapterLayout landing,
    int page, {
    required bool forward,
  }) {
    final session = _progressSession;
    if (session == null ||
        !session.isReady ||
        !_singlePublication(session) ||
        landing.task?.isDisposed == true) {
      return null;
    }

    if (landing.samePageAs(session.layout, page)) {
      // 动画将落在本章边缘。按那个页码查询，不能把刚翻过的一页当作下一次的目标。
      if (landing.paginatesInWindows) return null;
      final shown = session.copyWith(pageIndex: page);
      final next = forward ? _peekNext(shown) : _peekPrevious(shown);
      return next?.layout.paginatesInWindows == false ? next : null;
    }

    // 已经跨章的动画只借用目标章内的现成页，不能越过它再找第三章。
    final target = forward ? peekNext() : peekPrevious();
    if (target == null ||
        !landing.samePageAs(target.layout, page, target.pageIndex)) {
      return null;
    }
    final at = page + (forward ? 1 : -1);
    return landing.page(at) == null ? null : (layout: landing, pageIndex: at);
  }
}
