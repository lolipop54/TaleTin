part of 'reader_session_view_model.dart';

/// 集中章节排版、相邻章预取和过期结果丢弃，状态仍由主 Notifier 提交。
mixin _ReaderLayoutCoordinator on AsyncNotifier<ReaderSession> {
  StreamSubscription<ChapterLayout>? _layoutUpdates;
  ChapterLayout? _observedLayout;
  Locator? _sidebarResizeAnchor;
  Object? _catalogPage;

  // 只有被动交接章表才需要等当前手势。普通翻页不分配 Future，
  // 也不等待其他书、菜单动画、扫描或后台排版。
  bool _turnInProgress = false;
  Completer<void>? _turnFinished;
  void setTurnInProgress(bool active) {
    _turnInProgress = active;
    if (!active) {
      _turnFinished?.complete();
      _turnFinished = null;
    }
  }

  Future<void> _waitForTurn() async {
    while (_turnInProgress) {
      await (_turnFinished ??= Completer<void>()).future;
    }
  }

  /// 固定前记住正在读的文字。新页的页首可能更早，反复固定时仍用同一句。
  void rememberSidebarResizePosition() {
    final session = state.value;
    _sidebarResizeAnchor = session == null || session.scrolling
        ? null
        : session.currentAnchor;
  }

  ChapterLayoutTask? _displayLayoutTask;
  void Function()? _releaseDisplayLayoutTask;
  final _neighborPreparations = <_NeighborKey, Future<ChapterLayout>>{};
  LayoutToken? _neighborToken;
  // 预取时仓库已准备图片并交付原始正文。按排版任务保存二者的对应关系，
  // 避免落页时再向工作线程取一次，也避免用应用样式后的正文覆盖原始内容。
  final _preparedPublicationBodies = Expando<ChapterContent>();
  void Function()? _prefetchAfterPageShown;
  Ref get _sessionRef => ref;
  ReaderSession? get _visibleSession => state.value;
  void _notifyNeighbor(ReaderSession current) =>
      state = AsyncData(current.copyWith());
  bool _waitingForChapterEnd = false;
  bool _requestedBeforeSinglePage = false;
  ChapterLayout? _beforeSinglePage;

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
    _displayLayoutTask?.discardNextSection();
    final releasePrevious = _releaseDisplayLayoutTask;
    _releaseDisplayLayoutTask = task?.retainForDisplay();
    _displayLayoutTask = task;
    releasePrevious?.call();
  }

  /// 切章、跳转和听书追赶时，一起丢弃旧邻章、分段和未完成请求。
  LayoutToken _invalidateLayoutRequests() {
    _prefetchAfterPageShown = null;
    _waitingForChapterEnd = false;
    _requestedBeforeSinglePage = false;
    _beforeSinglePage = null;
    _displayLayoutTask?.discardNextSection();
    _observedLayout?.task?.pauseBackground();
    _token?.cancel();
    _neighborToken?.cancel();
    _neighborToken = null;
    final token = _token = LayoutToken(++_tokenVersion);
    _nextChapterLayout = null;
    _previousChapterLayout = null;
    return token;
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
      final current = latest.copyWith(layout: updated);
      state = AsyncData(current);
      _checkNextChapter(current);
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
    final writingChanged =
        _options != null &&
        _options!.settings.writingMode != options.settings.writingMode;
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
    final target =
        displayTarget ??
        speech?.$2 ??
        restored?.locator ??
        session.currentAnchor ??
        _pendingAnchor;
    await BookOpeningDiagnostics.measure(
      bookId,
      'reader.layout_pages',
      () => _layoutChapter(
        keepViewportTarget: keepTarget || writingChanged,
        chapterIndex: speech?.$1 ?? session.chapterIndex,
        options: options,
        anchor: target,
        prefetch: prefetch,
        targetFirst:
            session.isReady &&
            !options.settings.spreadEnabled &&
            !_mode.isOriginal,
      ),
    );
    if (ref.mounted && state.hasError) {
      BookOpeningDiagnostics.markLayoutFailure(bookId);
    }
  }

  /// 翻页过渡需要的下一页：章内下一页，或已预取的下一章首页。
  SpreadPageRef? peekNext() => _peekNext(state.value);

  SpreadPageRef? _peekNext(ReaderSession? session) {
    if (session == null || !session.isReady) return null;
    if (session.pageIndex + 1 < session.pageCount) {
      return (layout: session.layout!, pageIndex: session.pageIndex + 1);
    }
    if (!session.layout!.isComplete || session.layout!.hasLaterWindow) {
      // 首屏动画期间若已经续排，保留下一拖准备好的图片和文字。
      final ready = session.layout!.continuedSection(session.pageIndex);
      return ready == null
          ? null
          : (layout: ready, pageIndex: session.pageIndex + 1);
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
  SpreadPageRef? peekPrevious() => _peekPrevious(state.value);

  SpreadPageRef? _peekPrevious(ReaderSession? session) {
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
    // 横排长章向后翻只等目标页，后续交给原有的空闲补排。
    final targetFirst =
        forward && layout.paginatesInWindows && !layout.rightToLeft;
    final adjacent = await layout.adjacentPage(
      session.pageIndex,
      forward: forward,
      lookAhead: targetFirst ? 0 : 4,
    );
    checkCurrent();
    if (adjacent != null) {
      // 远跳只交付目标页。第一次取相邻页时可能已排到章末，当前页也仍是
      // 同一页。只用这个结果判断是否预读，不等动画结束，也不提前提交翻页。
      if (forward &&
          _waitingForChapterEnd &&
          _singlePublication(session) &&
          !layout.isComplete &&
          adjacent.layout.isComplete &&
          adjacent.layout.samePageAs(layout, session.pageIndex)) {
        _checkNextChapter(session.copyWith(layout: adjacent.layout));
      }
      return adjacent;
    }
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
    ReaderSession? replacement,
  }) async {
    final before = state.value;
    final session = replacement ?? before;
    if (session == null || options == null) return false;
    final chapter = session.chapters[chapterIndex];
    final contents = ref.read(chapterContentRepositoryProvider);
    final engine = ref.read(readerEngineProvider);
    final txt = session.book.format == BookFormat.txt;
    final deliverTargetFirst =
        targetFirst || (txt && chapter.textLength >= kLongTxtChapterLength);

    final older = _beforeSinglePage;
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
            replacement == null &&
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
          // 章表按估算长度分配进度时，先还原章内比例，再在真实正文里落点。
          final length = chapter.estimatedLength
              ? chapter.textLength
              : content.textLength;
          target = locatorForFraction(
            content: content,
            bookId: bookId,
            contentVersion: session.book.contentVersion,
            chapterId: chapter.id,
            fraction: length == 0 ? 0 : chapterOffset / length,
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
      // 被动换章表失败仍能继续读已显示的原文，交给内容订阅处理重试。
      if (replacement != null && !token.isCancelled) rethrow;
      if (!token.isCancelled && ref.mounted) state = AsyncError(error, stack);
      return false;
    } finally {
      releaseMatching?.call();
    }
    if (token.isCancelled) return false;
    if (replacement != null && !identical(state.value, before)) {
      final shown = state.value?.currentAnchor;
      if (shown == null || before?.currentAnchor?.samePosition(shown) != true) {
        return false;
      }
    }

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
          replacement: replacement,
        );
      } on LayoutCancelled {
        return false;
      } on Object catch (error, stack) {
        if (replacement != null && !token.isCancelled) rethrow;
        if (!token.isCancelled && ref.mounted) state = AsyncError(error, stack);
        return false;
      }
    }

    final pageIndex = switch ((target, chapterOffset, atChapterEnd)) {
      (final Locator target, _, _) => layout.pageIndexOf(target) ?? 0,
      (_, final int offset, _) => _pageForChapterOffset(
        layout,
        chapter,
        offset,
      ),
      // 空章节（没有正文，比如封面页）没有页，落回第 0 页而不是 -1
      (_, _, true) => layout.pageCount == 0 ? 0 : layout.pageCount - 1,
      _ => 0,
    };

    // 首屏还要等可直接翻到的跨章页，期间新的当前章不能被回收。
    final releasePreparingLayout = layout.task?.retainForDisplay();
    try {
      // 首屏只同步等待已可读的邻章，缺失区间在呈现后预读。
      final input = contents.session(bookId);
      bool ready(int i) =>
          i < 0 || i >= session.chapters.length || input?.available(i) != false;
      final deferMissing = !ready(chapterIndex - 1) || !ready(chapterIndex + 1);
      // 真正组成双页的另一页仍由双页阅读器按需等待。
      if (ReaderDeliveryExperiments.incremental &&
          prefetch &&
          !handoff &&
          !deferSpreadPrefetch &&
          !deliverTargetFirst &&
          !deferMissing &&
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

    // 排版或取邻章期间也可能刚开始翻页。旧页动画先落定，再由内容订阅
    // 按新页的原文位置重做交接，不能在半途换掉动画所依赖的章节。
    if (replacement != null) {
      if (_turnInProgress) await _waitForTurn();
      if (!ref.mounted || token.isCancelled) return false;
      if (!identical(state.value, before)) {
        final shown = state.value?.currentAnchor;
        if (shown == null ||
            before?.currentAnchor?.samePosition(shown) != true) {
          return false;
        }
      }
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
        if (older != null &&
            chapterIndex == session.chapterIndex - 1 &&
            chapterIndex > 0 &&
            layout.isComplete &&
            layout.pageCount == 1 &&
            !layout.paginatesInWindows) {
          _previousChapterLayout = _matchingChapterLayout(
            older,
            session,
            chapterIndex - 1,
            options,
          );
        }
      } else {
        _previousChapterLayout = session.layout;
      }
    }
    state = AsyncData(
      ReaderSession(
        book: session.book,
        pictures: state.value?.pictures ?? session.pictures,
        chapters: session.chapters,
        chapterIndex: chapterIndex,
        content: layout.readsBySection
            ? null
            : txt
            ? layout.content
            : content,
        layout: layout,
        spreadTarget:
            (options.settings.spreadEnabled ||
                    session.book.format.isImageArchive ||
                    keepViewportTarget ||
                    layout.rightToLeft) &&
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
    // 扫描换章表不是一次阅读操作。保留上屏确认，但只在下一次正常保存时写新比例。
    _catalogPage = replacement == null ? null : state.value?.visualPageKey;
    if (replacement == null) unawaited(persist());
    if (!prefetch) return true;
    void prepareNeighbors() {
      if (!handoff || _nextChapterLayout == null) {
        final shown = state.value!;
        if (_waitForChapterEnd(shown)) {
          _waitingForChapterEnd = true;
        } else {
          _prefetchNext(chapterIndex, options);
        }
      }
      // 反向预排不能挤占当前方向正在读取的图片。
      if ((session.pictures == null ||
              contents.session(bookId)?.available(chapterIndex - 1) != false) &&
          (!ReaderDeliveryExperiments.incremental || pageIndex == 0)) {
        _prefetchPrevious(chapterIndex, options);
      }
    }

    if (handoff ||
        deferSpreadPrefetch ||
        contents.session(bookId)?.available(chapterIndex + 1) == false) {
      _prefetchAfterPageShown = prepareNeighbors;
    } else {
      prepareNeighbors();
    }
    return true;
  }

  /// 供测试直接构造预取结果
  void debugSetNextChapterLayout(ChapterLayout? layout) =>
      _nextChapterLayout = layout;
}
