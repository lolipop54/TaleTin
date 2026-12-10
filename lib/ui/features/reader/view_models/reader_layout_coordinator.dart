part of 'reader_session_view_model.dart';

/// 集中章节排版、相邻章预取和过期结果丢弃，状态仍由主 Notifier 提交。
mixin _ReaderLayoutCoordinator on AsyncNotifier<ReaderSession> {
  StreamSubscription<ChapterLayout>? _layoutUpdates;
  ChapterLayout? _observedLayout;
  Locator? _sidebarResizeAnchor;

  /// 固定前记住正在读的文字。新页的页首可能更早，反复固定时仍用同一句。
  void rememberSidebarResizePosition() {
    final session = state.value;
    _sidebarResizeAnchor = session == null || session.scrolling ? null : session.currentAnchor;
  }

  ChapterLayoutTask? _displayLayoutTask;
  void Function()? _releaseDisplayLayoutTask;
  final _neighborPreparations = <Object, Future<ChapterLayout>>{};
  LayoutToken? _neighborToken;
  // 预取时仓库已准备图片并交付原始正文。按排版任务保存二者的对应关系，
  // 避免落页时再向工作线程取一次，也避免用应用样式后的正文覆盖原始内容。
  final _preparedPublicationBodies = Expando<ChapterContent>();
  void Function()? _prefetchAfterPageShown;

  void _rememberNeighborBody(
    ReaderSession session,
    ChapterLayout layout,
    ChapterContent body,
  ) {
    if (session.book.format.usesOriginalWebView && !_mode.isOriginal) {
      _preparedPublicationBodies[layout.identity] = body;
    }
  }

  /// 已交付的页仍可能需要继续补排，后台暂停时也要保留当前任务。
  void _retainDisplayLayout(ReaderSession? session) {
    final task = !_mode.isOriginal && session?.scrolling == false
        ? session?.layout?.task
        : null;
    if (identical(task, _displayLayoutTask)) return;
    final releasePrevious = _releaseDisplayLayoutTask;
    _releaseDisplayLayoutTask = task?.retainForDisplay();
    _displayLayoutTask = task;
    releasePrevious?.call();
  }

  /// 切章入口共用的排版失效处理：旧邻章和未完成请求必须一起失效。
  /// 听书追赶不经过手动排版入口，也不能继续沿用追赶前的翻页材料。
  LayoutToken _invalidateLayoutRequests() {
    _prefetchAfterPageShown = null;
    _observedLayout?.task?.pauseBackground();
    _token?.cancel();
    _neighborToken?.cancel();
    _neighborToken = null;
    final token = _token = LayoutToken(++_tokenVersion);
    _nextChapterLayout = null;
    _previousChapterLayout = null;
    return token;
  }

  /// 预取和动画准备的排版只能交给同一本书、同一目标章及同一版式。
  ChapterLayout? _matchingChapterLayout(
    ChapterLayout? layout,
    ReaderSession session,
    int index,
    LayoutOptions options,
  ) =>
      layout != null &&
          layout.task?.isDisposed != true &&
          layout.bookId == session.book.id &&
          layout.contentVersion == session.book.contentVersion &&
          layout.chapterId == session.chapters[index].id &&
          layout.options.layoutSignature == options.layoutSignature
      ? layout
      : null;

  /// 预取和用户翻页同时请求同一邻章时，共用正文准备与排版任务。
  Future<ChapterLayout> _prepareNeighborChapter(
    ReaderSession session,
    int index,
    LayoutOptions options, {
    bool atEnd = false,
    bool full = false,
    bool probe = false,
  }) {
    final version = _tokenVersion;
    // 手动翻页会取消旧的进度跳转，邻章仍应为当前页面完成准备。
    final token = _neighborToken ??= LayoutToken(version);
    final key = (
      version,
      session.chapters[index].id,
      options.layoutSignature,
      atEnd,
      full,
      probe,
    );
    return _neighborPreparations.putIfAbsent(key, () async {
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
        final load = txt ? contents.chapterForProgressLayout
            : probe ? contents.chapterForSpreadProbe : contents.chapterForDisplay;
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
        _neighborPreparations.remove(key);
      }
    });
  }

  void _watchLayout(ChapterLayout layout) {
    _observedLayout?.task?.pauseBackground();
    _observedLayout = layout;
    unawaited(_layoutUpdates?.cancel());
    _layoutUpdates = layout.updates.listen((updated) {
      final latest = state.value;
      if (!ref.mounted ||
          latest == null ||
          latest.layout?.identity != updated.identity ||
          !updated.samePageAs(latest.layout, latest.pageIndex)) {
        return;
      }
      // 后文只能补索引；不选择目标、不回报落点、不保存当前位置。
      state = AsyncData(latest.copyWith(layout: updated));
    });
  }

  String get bookId;
  LayoutOptions? get _options;
  set _options(LayoutOptions? value);
  ReadingPosition? get _listeningRestore;
  (int, Locator)? _spreadSpeechTarget(
    ReaderSession session,
    LayoutOptions options,
  );
  Map<ReadingLayoutMode, Locator> get _restoreArrivals;
  ReadingLayoutMode get _mode;
  ChapterLayout? get _nextChapterLayout;
  set _nextChapterLayout(ChapterLayout? value);
  ChapterLayout? get _previousChapterLayout;
  set _previousChapterLayout(ChapterLayout? value);
  LayoutToken? get _token;
  set _token(LayoutToken? value);
  int get _tokenVersion;
  set _tokenVersion(int value);
  Locator? get _pendingAnchor;
  set _pendingAnchor(Locator? value);

  ReadingPosition? _restoredPosition(Locator anchor);
  Future<void> persist();
  void cancelProgressNavigation();
  Locator? get displayTarget;
  void reportDisplayArrival(Locator anchor);

  /// LayoutBuilder 得到正文尺寸后调用。参数改变时重排并保留页首位置（设计文档 6.4）。
  /// 原书模式由 WebView 排版，[paginate] 和 [prefetch] 为 false 时只保存参数，
  /// 跳过当前章和邻章的简化排版，切回时按需补排（见 [setLayoutMode]）。
  /// 《天下刀宗》26 万字单章曾为重复排版花 2.2 秒，WebView 自己分栏花 1.5 秒。
  Future<void> applyViewport(
    LayoutOptions options, {
    bool prefetch = true,
    bool paginate = true,
  }) async {
    final session = state.value;
    if (session == null || (paginate && options.contentSize.isEmpty)) return;
    if (_options != null &&
        _options!.layoutSignature != options.layoutSignature) {
      cancelProgressNavigation();
    }
    final unchanged =
        session.isReady &&
        session.viewportSignature == options.layoutSignature &&
        _options?.layoutSignature == options.layoutSignature;
    if (!unchanged && ReaderRecoveryDiagnostics.observing) {
      ReaderRecoveryDiagnostics.record('applyViewport', {
        'width': options.contentWidth,
        'height': options.contentHeight,
        'previousWidth': _options?.contentWidth,
        'previousHeight': _options?.contentHeight,
        'paginate': paginate,
        'prefetch': prefetch,
        'chapter': session.chapterIndex,
        'page': session.pageIndex,
        'fontSize': options.settings.fontSize,
        'lineHeight': options.settings.lineHeight,
        'signatureChanged':
            _options?.layoutSignature != options.layoutSignature,
      });
    }
    _options = options;
    if (unchanged || !paginate) return;
    final restored = session.currentAnchor == null
        ? _listeningRestore
        : _restoredPosition(session.currentAnchor!);
    if (restored != null) _restoreArrivals.remove(_mode);
    final speech = displayTarget == null
        ? _spreadSpeechTarget(session, options)
        : null;
    final resizeAnchor = _sidebarResizeAnchor;
    final keepTarget =
        resizeAnchor != null &&
        session.currentAnchor?.samePosition(resizeAnchor) == true;
    _sidebarResizeAnchor = null;
    // 首次排版用上次退出的落点，已经在读时保留当前目标。
    final target = displayTarget ?? speech?.$2 ?? restored?.locator ??
        session.currentAnchor ?? _pendingAnchor;
    await BookOpeningDiagnostics.measure(
      bookId,
      'reader.layout_pages',
      () => _layoutChapter(
        keepViewportTarget: keepTarget,
        chapterIndex: speech?.$1 ?? session.chapterIndex,
        options: options,
        anchor: target,
        prefetch: prefetch,
        targetFirst: session.isReady && !options.settings.spreadEnabled && !_mode.isOriginal,
      ),
    );
    if (ref.mounted && state.hasError) {
      BookOpeningDiagnostics.markLayoutFailure(bookId);
    }
  }

  /// 翻页过渡需要的下一页：章内下一页，或已预取的下一章首页。
  ({ChapterLayout layout, int pageIndex})? peekNext() {
    final session = state.value;
    if (session == null || !session.isReady) return null;
    if (session.pageIndex + 1 < session.pageCount) {
      return (layout: session.layout!, pageIndex: session.pageIndex + 1);
    }
    if (!session.layout!.isComplete || session.layout!.hasLaterWindow) {
      return null;
    }
    final index = session.chapterIndex + 1;
    final next = index >= session.chapters.length
        ? null
        : _matchingChapterLayout(
            _nextChapterLayout,
            session,
            index,
            session.layout!.options,
          );
    if (next != null && next.page(0) != null) {
      return (layout: next, pageIndex: 0);
    }
    return null;
  }

  /// 翻页过渡需要的上一页：章内上一页，或已预取的上一章最后一页。
  ///
  /// 章首（pageIndex == 0）往回拖也要能看到上一页：跨章往回翻时上一章刚排过，
  /// 预取基本直接命中排版缓存，这里就能立刻给出它的最后一页。
  ({ChapterLayout layout, int pageIndex})? peekPrevious() {
    final session = state.value;
    if (session == null || !session.isReady) return null;
    if (session.pageIndex > 0) {
      if (session.layout!.page(session.pageIndex - 1) == null) return null;
      return (layout: session.layout!, pageIndex: session.pageIndex - 1);
    }
    final index = session.chapterIndex - 1;
    final previous = index < 0
        ? null
        : _matchingChapterLayout(
            _previousChapterLayout,
            session,
            index,
            session.layout!.options,
          );
    if (previous != null &&
        previous.isComplete &&
        !previous.hasLaterWindow &&
        previous.page(previous.pageCount - 1) != null) {
      return (layout: previous, pageIndex: previous.pageCount - 1);
    }
    return null;
  }

  /// 动画开始前补齐尚未预取的相邻页，不提前修改阅读位置。
  Future<({ChapterLayout layout, int pageIndex})?> prepareAdjacent(
    bool forward,
  ) async {
    try {
      return await prepareAdjacentForTurn(forward);
    } on LayoutCancelled {
      return null;
    }
  }

  /// 手动翻页只有查完相邻排版才确认书的边界；取消留给手势结束流程处理。
  Future<SpreadPageRef?> prepareAdjacentForTurn(bool forward) async {
    final session = state.value, options = _options;
    if (session == null || !session.isReady || options == null) {
      throw const LayoutCancelled(LayoutCancellationReason.requestSuperseded);
    }
    final version = _tokenVersion;
    bool current() =>
        ref.mounted &&
        _tokenVersion == version &&
        state.value?.pageIndex == session.pageIndex &&
        session.layout!.samePageAs(state.value?.layout, session.pageIndex) &&
        _options?.layoutSignature == options.layoutSignature;

    void checkCurrent() {
      if (!current()) {
        throw const LayoutCancelled(LayoutCancellationReason.requestSuperseded);
      }
    }

    final cached = forward ? peekNext() : peekPrevious();
    if (cached != null) {
      if (session.book.format == BookFormat.pdf) {
        // 排版还在内存中，不代表可重建的扫描图片仍在磁盘缓存中。
        // 翻页解码前补齐并保护图片，保留动画已使用的同一份排版。
        final chapter = session.chapters.firstWhere(
          (c) => c.id == cached.layout.chapterId,
        );
        await ref
            .read(chapterContentRepositoryProvider)
            .chapterForDisplay(bookId, chapter);
      }
      checkCurrent();
      return cached;
    }
    final layout = session.layout!;
    final adjacent = await layout.adjacentPage(
      session.pageIndex,
      forward: forward,
    );
    checkCurrent();
    if (adjacent != null) return adjacent;
    if (!forward && session.pageIndex > 0 && !layout.paginatesInWindows) {
      // 章内页序尚未回到 0 时，就算上一页暂时取不到，也不能跨章或报书首。
      throw const LayoutCancelled(LayoutCancellationReason.layoutInvalidated);
    }
    final target = await _readableNeighbor(
      session,
      session.chapterIndex,
      options,
      forward,
    );
    checkCurrent();
    if (target == null) return null;
    if (forward) {
      _nextChapterLayout = target.layout;
    } else {
      _previousChapterLayout = target.layout;
    }
    return target;
  }

  Future<bool> _layoutChapter({
    required int chapterIndex,
    required LayoutOptions? options,
    required Locator? anchor,
    bool atChapterEnd = false,
    int? chapterOffset,
    bool prefetch = true,
    ChapterLayout? preparedLayout,
    bool targetFirst = false,
    bool keepViewportTarget = false,
  }) async {
    final session = state.value;
    if (session == null || options == null) return false;
    final chapter = session.chapters[chapterIndex];
    final contents = ref.read(chapterContentRepositoryProvider);
    final engine = ref.read(readerEngineProvider);
    final txt = session.book.format == BookFormat.txt;
    final deliverTargetFirst =
        targetFirst || (txt && chapter.textLength >= kLongTxtChapterLength);

    final token = _invalidateLayoutRequests();

    final ChapterLayout layout;
    ChapterContent? content;
    Locator? target = anchor;
    final matching = _matchingChapterLayout(
      preparedLayout,
      session,
      chapterIndex,
      options,
    );
    // 只有前后翻页会传入已准备的目标。动画即将交还这页时，
    // 用户还没翻到的第三章不应拦住当前正文。
    final handoff =
        matching != null &&
        !_mode.isOriginal &&
        !session.scrolling &&
        session.book.format.usesOriginalWebView;
    final deferSpreadPrefetch =
        !_mode.isOriginal &&
        options.settings.spreadEnabled &&
        !session.scrolling &&
        session.book.format.usesOriginalWebView;
    // 读取正式正文时仍可能有别的排版请求，先保护已选中的预取结果。
    final releaseMatching = matching?.task?.retainForDisplay();
    try {
      final indexed = matching?.readsBySection == true
          ? matching
          : _mode.isOriginal
          ? null
          : await _layoutIndexedChapter(
              ref,
              bookId,
              session,
              chapterIndex,
              options,
              target: anchor,
              chapterOffset: chapterOffset,
              atEnd: atChapterEnd,
              targetFirst: deliverTargetFirst,
              token: token,
            );
      if (indexed != null) {
        layout = indexed;
        if (target == null && chapterOffset != null) {
          target = layout.locatorAtChapterOffset(chapterOffset);
        }
      } else {
        // PDF原页只需定位数据；电子书排版前仍须经过仓库准备真实图片。
        content = handoff
            ? _preparedPublicationBodies[matching.identity]
            : null;
        content ??=
            session.book.format != BookFormat.pdf &&
                chapterIndex == session.chapterIndex &&
                session.content != null
            ? session.content!
            : await (txt ||
                      (deliverTargetFirst &&
                          session.book.format.usesOriginalWebView)
                  ? contents.chapterForProgressLayout(bookId, chapter)
                  : contents.chapterForDisplay(bookId, chapter));
        if (token.isCancelled) return false;
        if (target == null &&
            chapterOffset != null &&
            ReaderDeliveryExperiments.contentTarget) {
          target = locatorForFraction(
            content: content,
            bookId: bookId,
            contentVersion: session.book.contentVersion,
            chapterId: chapter.id,
            fraction: content.textLength == 0
                ? 0
                : chapterOffset / content.textLength,
          );
        }
        final request = LayoutRequest(
          book: session.book,
          bookId: bookId,
          contentVersion: session.book.contentVersion,
          chapter: chapter,
          content: content,
          options: options,
          targetFirst: deliverTargetFirst,
          allowPageRestart:
              chapterOffset != null &&
              !_mode.isOriginal &&
              !session.scrolling &&
              session.book.format.usesOriginalWebView,
        );
        layout =
            matching ??
            await traceTurnStep(
              'load simplified-layout',
              () =>
                  chapterOffset != null &&
                      !ReaderDeliveryExperiments.contentTarget
                  ? engine.layoutChapter(request, token: token)
                  : engine.layoutWindow(
                      request,
                      target: target,
                      atEnd: atChapterEnd,
                      token: token,
                    ),
            );
      }
    } on LayoutCancelled {
      return false;
    } on Object catch (error, stack) {
      if (!token.isCancelled && ref.mounted) state = AsyncError(error, stack);
      return false;
    } finally {
      releaseMatching?.call();
    }
    if (token.isCancelled) return false;

    if (layout.isEmpty && !_mode.isOriginal) {
      // 目录或旧进度也可能直接指向空锚点。等可读页准备好后再替换当前画面。
      try {
        final neighbor =
            await _readableNeighbor(
              session,
              chapterIndex,
              options,
              !atChapterEnd,
            ) ??
            await _readableNeighbor(
              session,
              chapterIndex,
              options,
              atChapterEnd,
            );
        if (token.isCancelled || !ref.mounted) return false;
        if (neighbor == null) throw const ReaderFailure('这本书没有可阅读的正文');
        final index = session.chapters.indexWhere(
          (c) => c.id == neighbor.layout.chapterId,
        );
        return await _layoutChapter(
          chapterIndex: index,
          options: options,
          anchor: null,
          atChapterEnd: index < chapterIndex,
          preparedLayout: neighbor.layout,
          prefetch: prefetch,
        );
      } on LayoutCancelled {
        return false;
      } on Object catch (error, stack) {
        if (!token.isCancelled && ref.mounted) state = AsyncError(error, stack);
        return false;
      }
    }

    final pageIndex = switch ((target, chapterOffset, atChapterEnd)) {
      (final Locator target, _, _) => layout.pageIndexOf(target) ?? 0,
      (_, final int offset, _) => _pageForChapterOffset(layout, offset),
      // 空章节（没有正文，比如封面页）没有页，落回第 0 页而不是 -1
      (_, _, true) => layout.pageCount == 0 ? 0 : layout.pageCount - 1,
      _ => 0,
    };

    // 首屏还要等可直接翻到的跨章页，期间新的当前章不能被回收。
    final releasePreparingLayout = layout.task?.retainForDisplay();
    try {
      // PDF一页就是一个内部章。跳转先显示目标页，不等待两侧扫描页提图；
      // 后面的预取仍准备相邻页，用户立刻翻页时也沿用等待目标就绪的流程。
      if (ReaderDeliveryExperiments.incremental &&
          prefetch &&
          !handoff &&
          !deferSpreadPrefetch &&
          !deliverTargetFirst &&
          session.book.format != BookFormat.pdf) {
        Future<ChapterLayout> neighbor(int index, bool atEnd) =>
            _prepareNeighborChapter(session, index, options, atEnd: atEnd);

        // 只把直接可翻到的跨章页列为首屏必需，普通中部目标不排无关前章。
        if (!options.settings.spreadEnabled &&
            pageIndex == 0 &&
            chapterIndex > 0 &&
            _canPrefetchChapter(session, chapterIndex - 1)) {
          final previous = await neighbor(chapterIndex - 1, true);
          if (token.isCancelled) return false;
          _previousChapterLayout = previous;
        }
        if (layout.isComplete &&
            !layout.hasLaterWindow &&
            pageIndex + 1 >= layout.pageCount &&
            chapterIndex + 1 < session.chapters.length &&
            _canPrefetchChapter(session, chapterIndex + 1)) {
          final next = await neighbor(chapterIndex + 1, false);
          if (token.isCancelled) return false;
          _nextChapterLayout = next;
        }
        if (token.isCancelled) return false;
      }
    } on LayoutCancelled {
      return false;
    } finally {
      releasePreparingLayout?.call();
    }

    // 上次的位置用完了（第一次排版就落在它那一页）
    _pendingAnchor = null;

    // 原书模式下位置由 WebView 上报，重排（改字号、改窗口尺寸）不该把它丢掉：
    // 只有还在同一章时才带过去——换到别的章，旧位置就作废了
    final keepOriginal =
        _mode.isOriginal && chapterIndex == session.chapterIndex;

    if (handoff) {
      // 刚离开的页就是反方向下一次手势的目标，保留动画使用过的页片段。
      if (atChapterEnd) {
        _nextChapterLayout = session.layout;
      } else {
        _previousChapterLayout = session.layout;
      }
    }
    state = AsyncData(
      ReaderSession(
        book: session.book,
        chapters: session.chapters,
        chapterIndex: chapterIndex,
        content: layout.readsBySection
            ? null
            : txt
            ? layout.content
            : content,
        layout: layout,
        spreadTarget:
            (options.settings.spreadEnabled || keepViewportTarget) &&
                target != null &&
                layout.pageIndexOf(target) == pageIndex
            ? target
            : null,
        pageIndex: layout.pageCount == 0
            ? 0
            : pageIndex.clamp(layout.firstPage, layout.pageCount - 1),
        viewportSignature: options.layoutSignature,
        originalAnchor: keepOriginal ? session.originalAnchor : null,
        originalFraction: keepOriginal ? session.originalFraction : 0,
        originalContentProgress:
            keepOriginal && session.originalContentProgress,
      ),
    );
    _watchLayout(layout);
    final arrival = state.value?.currentAnchor;
    if (arrival != null) reportDisplayArrival(arrival);
    // 打开书、换章、重排之后都记一次位置：退出应用再进来能接着读
    unawaited(persist());
    if (!prefetch) return true;
    void prepareNeighbors() {
      if (!handoff || _nextChapterLayout == null) {
        _prefetchNext(chapterIndex, options);
      }
      if (!ReaderDeliveryExperiments.incremental || pageIndex == 0) {
        _prefetchPrevious(chapterIndex, options);
      }
    }

    if (handoff || deferSpreadPrefetch) {
      _prefetchAfterPageShown = prepareNeighbors;
    } else {
      prepareNeighbors();
    }
    return true;
  }

  /// 预取下一章：让章末翻页不需要等待排版（界面上的「下一章首页」也用它）
  void _prefetchNext(int chapterIndex, LayoutOptions options) {
    final session = state.value;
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
        );
        // 参数或书变了就丢弃这份预取
        final latest = state.value;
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
        final current = state.value;
        if (current != null) state = AsyncData(current.copyWith());
      } on LayoutCancelled {
        // 参数变化导致作废，忽略
      } on Object catch (error) {
        if (ref.mounted && isSourceChange(error)) {
          ref.read(readerSourceChangeProvider(bookId).notifier).markChanged();
        }
        // 预取失败不影响当前阅读，真正翻页时会再试一次
      }
    }());
  }

  /// 预取上一章：章首往回拖动时能直接滑出上一章的最后一页。
  ///
  /// 跨章往回翻时上一章刚排过，通常直接命中排版缓存，代价可以忽略；
  /// 从目录跳到中间某章时则要排一次完整的上一章，和下一章预取同量级。
  void _prefetchPrevious(int chapterIndex, LayoutOptions options) {
    final session = state.value;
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
    bool hasPreparedPrevious() =>
        _matchingChapterLayout(
          _previousChapterLayout,
          session,
          previousIndex,
          options,
        ) !=
        null;
    if (hasPreparedPrevious()) return;
    final signature = options.layoutSignature;
    final version = _tokenVersion;
    unawaited(() async {
      try {
        final layout = await _prepareNeighborChapter(
          session,
          previousIndex,
          options,
          atEnd: true,
          full: session.book.format != BookFormat.pdf,
        );
        // 参数或书变了就丢弃这份预取
        final latest = state.value;
        if (_tokenVersion != version ||
            latest == null ||
            latest.viewportSignature != signature ||
            latest.chapterIndex != chapterIndex) {
          return;
        }
        // 手势可能已经准备了上一页；迟到的预取不能把动画的页片段换掉。
        if (hasPreparedPrevious()) return;
        _previousChapterLayout = layout;
        traceTurn(
          'prefetch previous ready chapter=$previousIndex pages=${layout.pageCount}',
        );
        // 通知一次界面：上一章的最后一页可以参与翻页过渡了（prefetch 不在 state 里，
        // 但拖动过渡要用到它）
        final current = state.value;
        if (current != null) state = AsyncData(current.copyWith());
      } on LayoutCancelled {
        // 参数变化导致作废，忽略
      } on Object catch (error) {
        if (ref.mounted && isSourceChange(error)) {
          ref.read(readerSourceChangeProvider(bookId).notifier).markChanged();
        }
        // 预取失败不影响当前阅读，真正翻页时会再排一次
      }
    }());
  }

  /// 供测试直接构造预取结果
  void debugSetNextChapterLayout(ChapterLayout? layout) =>
      _nextChapterLayout = layout;
}
