part of 'chapter_layout.dart';

/// 同参数只有一个迭代器。目标请求可取消，但不会销毁其他消费者需要的页面。
class ChapterLayoutTask {
  ChapterLayoutTask({
    required this.bookId,
    required this.contentVersion,
    required this.chapter,
    required ChapterContent? content,
    required this.options,
    this._indexedSections,
    this._vertical,
    this.verticalSections = false,
    this.prepareSectionOptions,
    this.measurementCache,
    this.verticalMeasurements,
    this.verticalStore,
    this.onExactPages,
    this.knownWindow,
    this.onPageSealed,
    this.onCheckpoint,
    this.readCheckpoint,
    this.readPageWindow,
  }) : _wholeContent =
           _vertical?.composer.content ??
           (content == null
               ? null
               : CssLayoutStyles.resolve(content, options)) {
    final whole = _wholeContent;
    _wholeDisplayTree =
        _vertical?.composer.tree ??
        (whole == null ? null : DisplayTree.build(whole));
    _txtWindows =
        _vertical == null &&
            whole != null &&
            usesTxtWindows(chapter, whole, options)
        ? TxtChapterSections(whole.blocks.map((block) => block.textLength))
        : null;
    if (_vertical != null) {
      _pages = _vertical!.pages;
    } else if (whole != null) {
      _source = _newSource();
      _steps = _paginate(_source);
      _windowReady = true;
    }
    _mapper = LocatorMapper(
      bookId: bookId,
      contentVersion: contentVersion,
      chapterId: chapter.id,
    );
    _totalLength = whole == null
        ? chapter.textLength
        : _txtWindows?.textLength ?? _mapper.totalLength(whole.blocks);
  }

  static bool usesTxtWindows(
    Chapter chapter,
    ChapterContent content,
    LayoutOptions options,
  ) =>
      options.insertChapterTitle &&
      chapter.textLength >= kLongTxtChapterLength &&
      content.blocks.length > 1 &&
      content.displaySourceJson == null &&
      content.tables.isEmpty;

  final String bookId;
  final int contentVersion;
  final Chapter chapter;
  final ChapterContent? _wholeContent;
  ChapterContent get content =>
      _wholeContent ?? _vertical?.composer.content ?? _source.content;
  final LayoutOptions options;
  final BlockMeasurementCache? measurementCache;
  final VerticalMeasurements? verticalMeasurements;
  final LayoutCheckpointStore? verticalStore;
  // 只交接前台请求量出的文字。后台全章补排不占用即将上屏的段落名额。
  late final MeasuredParagraphs? paragraphs = options.pageInk == null
      ? null
      : MeasuredParagraphs((caption) {
          if (_foreground == 0) return null;
          final ink = options.pageInk!;
          return caption ? ink.secondary : ink.primary;
        });
  final void Function(ExactPageCount)? onExactPages;
  final VoidCallback? onPageSealed;
  final Future<int?> Function(int window, int offset, int windows)? knownWindow;
  final void Function(Map<String, Object?>)? onCheckpoint;
  final Future<Map<String, dynamic>?> Function(
    int? throughCursor,
    int afterBlocks,
  )?
  readCheckpoint;
  final Future<Map<String, dynamic>?> Function(PageCheckpointTarget, int?)?
  readPageWindow;
  late final DisplayTree? _wholeDisplayTree;
  DisplayTree get _displayTree =>
      _wholeDisplayTree ??
      _vertical?.composer.tree ??
      _source.measurer.displayTree!;
  late _LazyMeasuredBlocks _source;
  late Iterator<PageSlice?> _steps;
  late final LocatorMapper _mapper;
  late final int _totalLength;
  late final TxtChapterSections? _txtWindows;
  final ChapterSections? _indexedSections;
  late final NativeSectionStyles? _sectionStyles = _indexedSections == null
      ? null
      : NativeSectionStyles();
  int? _shownPage;
  int _preparationId = 0;
  Future<ChapterContent?>? _nextBody;

  /// 只从确认上屏的精排书页面触发。旧快照不能让已换段的任务开始预读。
  void prepareNextSection(ChapterLayout layout, int page) {
    if (isDisposed ||
        !layout.hasLaterWindow ||
        _indexedSections == null ||
        layout.sectionIndex != _txtWindow ||
        !identical(layout.task, this) ||
        layout.page(page) == null) {
      return;
    }
    _shownPage = page;
    _prepareNearEnd();
  }

  void discardNextSection() {
    _shownPage = null;
    _preparationId++;
    _nextBody = null;
  }

  final bool verticalSections;
  VerticalPaginator? _vertical;
  _VerticalIndex _verticalIndex = _VerticalIndex();
  final _verticalWindows =
      <int, ({VerticalPaginator pager, _VerticalIndex index})>{};
  final Future<LayoutOptions> Function(ChapterContent)? prepareSectionOptions;
  bool _windowReady = false;
  int _txtWindow = 0;
  final _windowPageCounts = <int, int>{};
  final _windowTailCounts = <String, int>{};
  final _windowPageStarts = <int>[0];
  int get _txtWindowCount =>
      _indexedSections?.count ?? _txtWindows?.starts.length ?? 0;
  int get _txtOffset => _windowOffset(_txtWindow);
  int _windowOffset(int window) =>
      _indexedSections?.offsetOf(window) ??
      _txtWindows?.starts[window].offset ??
      0;
  var _pages = <PageSlice>[];
  final _recentTxtWindows = <int, _TxtPageWindowState>{};
  final _pinnedTxtWindows = <int, int>{};
  final _pageRestarts = <List<int>>[];
  List<int>? _restart;
  // 长 TXT 的页序只在一个窗口内连续。窗口用起始文字位置区分，
  // 跨窗口翻页由 adjacentPage 交接，进度始终按真实文字位置计算。
  int get _firstPage => _vertical?.firstPage ?? _restart?[0] ?? _txtOffset;
  int get _pageCount => _firstPage + _pages.length;
  final _events = StreamController<ChapterLayout>.broadcast(sync: true);
  Future<void> _flight = Future.value();
  bool _complete = false, _background = false, _wantBackground = false;
  LayoutCancellationReason? _disposalReason;
  bool get isDisposed => _disposalReason != null;
  Object? _failure;
  int _foreground = 0;
  int _visibleUsers = 0;
  int _savedPages = 0;
  int _checkpointLimit = 0;
  Timer? _timer;
  Completer<void>? _wake;
  ChapterLayout? _snapshot;
  Stream<ChapterLayout> get updates => _events.stream;
  bool get isInUse => _foreground > 0 || _wantBackground || _visibleUsers > 0;

  /// 已交付的页面还需要用这份任务查找相邻页，即使此时没有后台补排。
  VoidCallback retainForDisplay() {
    _visibleUsers++;
    return () => _visibleUsers--;
  }

  void _checkActive([LayoutToken? token]) {
    if (_disposalReason case final reason?) throw LayoutCancelled(reason);
    if (token?.isCancelled ?? false) throw const LayoutCancelled();
  }

  int _maxStepUs = 0;
  int _stepUs = 0;
  late bool _cacheMore = _txtWindowCount == 0;

  _LazyMeasuredBlocks _newSource([
    int rowBase = 0,
    ChapterContent? section,
    LayoutOptions? sectionOptions,
  ]) {
    final activeOptions = sectionOptions ?? options;
    final body = section == null
        ? _wholeContent!
        : CssLayoutStyles.resolve(
            section,
            activeOptions,
            sectionStyles: _sectionStyles,
          );
    return _LazyMeasuredBlocks(
      chapter,
      body,
      activeOptions,
      measurementCache,
      paragraphs: paragraphs,
      cacheEnabled: onCheckpoint != null,
      countOnly: onPageSealed != null,
      displayTree: _wholeDisplayTree ?? DisplayTree.build(body),
      rowBase: rowBase,
      startBlock: _txtWindows?.starts[_txtWindow].paragraph ?? 0,
      endBlock: _txtWindowEnd,
      includeChapterTitle: _indexedSections == null || _txtWindow == 0,
    );
  }

  int? get _txtWindowEnd {
    final windows = _txtWindows;
    if (windows == null) return null;
    final next = _txtWindow + 1;
    return next < windows.starts.length
        ? windows.starts[next].paragraph
        : windows.paragraphCount;
  }

  Iterator<PageSlice?> _paginate(
    _LazyMeasuredBlocks source, [
    List<int>? restart,
  ]) => _paginator(source, _firstPage)
      .steps(
        source,
        onPageSealed: onPageSealed,
        canStartBlock: _indexedSections != null && onPageSealed == null
            ? source.canStartBlock
            : null,
        releaseBefore: onPageSealed == null ? null : source.releaseBefore,
        firstPage: _firstPage,
        firstBlock: restart == null ? 0 : 1,
        firstLine: restart?[2] ?? 0,
        onBoundary: onCheckpoint != null || readPageWindow != null
            ? _recordBoundary
            : null,
      )
      .iterator;

  ChapterPaginator _paginator(_LazyMeasuredBlocks source, int firstPage) =>
      ChapterPaginator(
        onLastPage: onPageSealed == null
            ? (index) => source.lastPageIndex = index
            : null,
        parallelFlow: source._parallel,
        compactIllustrations: source.content.pdfPage == null,
        pageHeight: options.contentHeight,
        chapterStarts: spreadChapterStarts(
          source.content,
          options,
          source.measurer.displayTree!,
        ),
        measurer: source.measurer,
        backgroundOnlyAnchor: () => backgroundOnlyPageAnchor(source.content),
        containerSizing: () => ContainerFlowSizing.build(
          source.measurer.displayTree!,
          ChapterStyler.layoutTableOf(source.content),
          options,
        ),
        pageImages: firstPage == 0
            ? source.measurer.pageImagesOf(source.content)
            : const [],
      );

  void _recordBoundary(int page, int row, int line) {
    if (row < 1 || page - (_pageRestarts.lastOrNull?[0] ?? 0) < 24) return;
    final block = _source.values[row];
    final ordinal = _displayTree.blockIndexById[block.blockId];
    if (ordinal == null || block.isDecoration || block.tableId != null) return;
    final offset = block.lines.isEmpty
        ? 0
        : (block.lines[line].start - block.displayPrefixLength).clamp(
            0,
            block.text.length,
          );
    _pageRestarts.add([
      page,
      _source.rowBase + row,
      line,
      ordinal,
      offset,
      (_restart?[5] ?? 0) + _source.consumedBefore[row - 1],
    ]);
  }

  void _replaceWindow(
    _LazyMeasuredBlocks source,
    List<int>? restart, {
    bool cacheMore = true,
  }) {
    _source = source;
    _restart = restart;
    _steps = _paginate(source, restart);
    _pages.clear();
    _pageRestarts.clear();
    if (restart != null) _pageRestarts.add(restart);
    _complete = false;
    _snapshot = null;
    _cacheMore = cacheMore;
    _savedPages = _checkpointLimit = 0;
  }

  Future<bool> _tryPageRestart(
    PageCheckpointTarget target,
    int? through,
    LayoutToken? token, {
    required bool earlier,
  }) async {
    final read = readPageWindow;
    if (read == null) return false;
    final data = await read(target, through);
    _checkActive(token);
    if (data == null) return false;
    try {
      final point = (data['_pageRestart'] as List).cast<int>();
      if (point.length != 6 ||
          (!earlier && point[0] < _pageCount) ||
          point[3] >= content.blocks.length) {
        return false;
      }
      final source = _newSource(point[1] - 1);
      if (!source.restore(data) || source.values.length < 2) return false;
      final first = source.values[1];
      if (first.blockId != content.blocks[point[3]].id ||
          first.isDecoration ||
          first.tableId != null ||
          point[2] >= (first.lines.isEmpty ? 1 : first.lines.length)) {
        return false;
      }
      _replaceWindow(source, point, cacheMore: data['_hasMore'] == true);
      return true;
    } on Object {
      // 缓存异常回到常规排版，已交付页面仍持有原快照。
      return false;
    }
  }

  Future<void> _restoreTo(int? cursor) async {
    if (readCheckpoint == null ||
        !_cacheMore ||
        (cursor != null && cursor <= _source.cursor)) {
      return;
    }
    final data = await readCheckpoint!(
      cursor,
      _source.rowBase + _source.values.length,
    );
    _checkActive();
    final trace = ReaderWorkTrace.start('layout.checkpoint.restore', {
      'chapter': chapter.ordinal,
      'throughCursor': cursor,
    });
    try {
      final restored = data != null && _source.restore(data);
      _cacheMore = restored && data['_hasMore'] == true;
      trace?.details.addAll({
        'restored': restored,
        'blocks': _source.values.length,
        'cursor': _source.cursor,
      });
      if (restored) _snapshot = null;
    } finally {
      trace?.finish();
    }
  }

  bool restoreCheckpoint(Map<String, dynamic> data) {
    if (_pages.isNotEmpty) return false;
    try {
      return _source.restore(data);
    } on Object {
      return false;
    }
  }

  void _saveCheckpoint() {
    if (onCheckpoint == null) return;
    final limit = _source.checkpointRowCount;
    if (limit == 0) return;
    _savedPages = _pages.length;
    if (_source.encodedThrough < limit) {
      _checkpointLimit = limit;
      return;
    }
    _publishCheckpoint(limit);
  }

  void _publishCheckpoint(int limit) {
    _checkpointLimit = 0;
    onCheckpoint!({
      // 用「已交付」的游标：等待下一块的 pending 块不能算进断点。
      'cursor': _source.checkpointCursorAt(limit - 1),
      if (_source.rowBase != 0) '_from': _source.rowBase,
      'blocks': _source.checkpointRows(limit),
      if (_pageRestarts.isNotEmpty)
        'pageRestarts': [
          for (final point in _pageRestarts)
            if (point[1] < _source.rowBase + limit) point,
        ],
    });
  }

  ChapterLayout get snapshot => _snapshot ??= _view(copy: true);

  /// 交给界面的快照冻结列表；同步查目标时直接读任务自己的追加列表。
  /// 内部视图不能交付或跨 await 持有，否则旧画面会看见后续追加的页面。
  ChapterLayout _view({required bool copy}) => _vertical != null
      ? _verticalView(copy)
      : ChapterLayout._(
          bookId: bookId,
          contentVersion: contentVersion,
          chapterId: chapter.id,
          chapterTitle: chapter.title,
          blocks: copy ? List.unmodifiable(_source.values) : _source.values,
          pages: copy ? List.unmodifiable(_pages) : _pages,
          mapper: _mapper,
          totalLength: _totalLength,
          content: content,
          options: _source.options,
          task: this,
          isComplete: _complete,
          firstPage: _firstPage,
          consumedBeforeWindow: _restart?[5] ?? _txtOffset,
          txtWindow: _txtWindowCount == 0 ? null : _txtWindow,
          // 只追加索引，不修改既有页或块顺序。旧快照未覆盖的目标仍返回 null。
          measuredById: _source.measuredById,
          blockOrders: _source.orders,
          // 和块索引一样只追加；恢复更早窗口时旧快照仍持有原来的累计表。
          consumedBefore: _source.consumedBefore,
        );

  Future<T> _serial<T>(Future<T> Function() work) {
    final next = _flight.then((_) => work());
    _flight = next.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return next;
  }

  bool _step() {
    _checkActive();
    if (_failure != null) throw _failure!;
    if (_complete) return false;
    final watch = readerWorkTraceEnabled ? (Stopwatch()..start()) : null;
    final moved = _steps.moveNext();
    if (watch != null) {
      final elapsed = watch.elapsedMicroseconds;
      _stepUs += elapsed;
      if (elapsed > _maxStepUs) _maxStepUs = elapsed;
    }
    if (moved) {
      final page = _steps.current;
      if (page == null) return true;
      _pages.add(page);
      _snapshot = null;
      // 恰好排到目标后的第四页时，快翻期间可能没有下一次空闲补排。
      // 只在分页器明确报告的最后一页到手后结束，不能把暂时排好的页当作章末。
      if (page.index != _source.lastPageIndex) return true;
    }
    _complete = true;
    _prepareNearEnd();
    onExactPages?.call((
      chapter: chapter.ordinal,
      window: _txtWindowCount == 0 ? -1 : _txtWindow,
      offset: _txtOffset,
      windows: _txtWindowCount == 0 ? 1 : _txtWindowCount,
      pages: _txtWindowCount == 0 ? _pageCount : _pages.length,
    ));
    if (_txtWindowCount > 0) _windowPageCounts[_txtWindow] = _pages.length;
    _snapshot = null;
    return false;
  }

  /// 请求目标页及指定数量的后页。前页已在确定的前缀里；章末须推进至 EOF。
  Future<ChapterLayout> ensure({
    Locator? target,
    int? chapterOffset,
    int? page,
    bool atEnd = false,
    LayoutToken? token,
    int lookAhead = 4,
    int foregroundBudgetUs = 2000,
    NeighborPause? pauseNeighbor,
    bool deferCheckpointEncoding = false,
    bool allowPageRestart = false,
    int? txtWindow,
  }) async {
    _foreground++;
    try {
      return await _serial(() async {
        _checkActive(token);
        await EnglishHyphenation.prepare();
        if (_txtWindowCount > 0) {
          final indexed = _indexedSections;
          final paragraph = target == null
              ? 0
              : (indexed == null
                        ? _displayTree.blockIndexById[target.blockId]
                        : indexed.orderOf(target.blockId)) ??
                    0;
          final window =
              txtWindow ??
              (atEnd
                  ? _txtWindowCount - 1
                  : indexed == null
                  ? _txtWindows!.containingParagraph(paragraph)
                  : chapterOffset == null
                  ? indexed.forBlock(target?.blockId ?? indexed.firstBlockId)
                  : indexed.forOffset(chapterOffset));
          // 只有向前接下一段时请求的就是段首，定位到中间和倒翻仍需完整准备。
          await _selectTxtWindow(
            window,
            token,
            fromStart:
                txtWindow != null &&
                !atEnd &&
                target == null &&
                chapterOffset == null &&
                page == null,
          );
        }
        final anchor = chapterOffset == null
            ? target
            : _view(copy: false).locatorAtChapterOffset(chapterOffset);
        if (_vertical != null) {
          return _ensureVertical(
            anchor,
            page,
            atEnd,
            token,
            lookAhead,
            foregroundBudgetUs,
          );
        }
        final targetBlock = anchor == null
            ? null
            : _displayTree.blockIndexById[anchor.blockId];
        final mathWork =
            _indexedSections != null &&
                onPageSealed == null &&
                !atEnd &&
                anchor == null &&
                _restart == null
            ? _source.measurer.startPageMath(content)
            : _source.measurer.prepareMath(content);
        if (mathWork != null) await mathWork;
        final restart = _restart;
        final earlier =
            restart != null &&
            (anchor == null
                ? !atEnd && (page ?? 0) < _firstPage
                : targetBlock == null ||
                      targetBlock < restart[3] ||
                      targetBlock == restart[3] &&
                          anchor.utf16Offset <= restart[4]);
        var resumed = false;
        if (earlier ||
            (allowPageRestart &&
                targetBlock != null &&
                _view(copy: false)._pageIndexOf(anchor!) == null)) {
          resumed = await _tryPageRestart(
            (
              block: targetBlock,
              offset: anchor?.utf16Offset ?? 0,
              page: anchor == null ? page ?? 0 : null,
            ),
            targetBlock == null ? null : targetBlock + 1,
            token,
            earlier: earlier,
          );
          if (earlier && !resumed) _replaceWindow(_newSource(), null);
        }
        if (atEnd) {
          await _restoreTo(null);
        } else if (targetBlock != null) {
          await _restoreTo(targetBlock + 1);
        } else if (_pageCount <= (page ?? 0)) {
          await _restoreTo(_source.cursor + 1);
        }
        final trace = ReaderWorkTrace.start('layout.window', {
          'chapter': chapter.ordinal,
          'blocks': content.blocks.length,
          'atEnd': atEnd,
          'checkpointPage': resumed ? _firstPage : null,
          if (_txtWindowCount > 0) 'txtWindow': _txtWindow,
          'preparedPages': _pages.length,
        });
        final batch = Stopwatch()..start();
        final startStepUs = _stepUs;
        final startMeasureUs = _source.measureUs;
        final startEncodeUs = _source.encodeUs;
        _source.deferCheckpointEncoding = deferCheckpointEncoding;
        int? targetPage;
        var searchedPages = 0;
        try {
          while (true) {
            _checkActive(token);
            if (anchor != null &&
                targetPage == null &&
                (_pages.length > searchedPages || _complete)) {
              // 封口页不再变化，已经查过且没有目标的页无需反复扫描。
              // 不为每个测量步骤复制全部块/页；长章冷跳转保持线性推进。
              targetPage = _view(copy: false)
                  ._pageIndexOf(anchor, fromPage: searchedPages);
              searchedPages = _pages.length;
            }
            final index = anchor == null ? page ?? _firstPage : targetPage;
            if (_complete ||
                (!atEnd && index != null && _pageCount > index + lookAhead)) {
              break;
            }
            // 已确认磁盘没有后续分段时，纯计算步骤无需反复挂起再恢复。
            if (_cacheMore &&
                readCheckpoint != null &&
                _source.needsCachedRows) {
              await _restoreTo(_source.cursor + 1);
            }
            if (_source.waitingForMath case final work?) {
              if (!atEnd && index != null && _pageCount > index) break;
              await work;
              _checkActive(token);
            }
            if (pauseNeighbor != null) {
              while (true) {
                final work = _source.prepareLongParagraph(
                  pauseNeighbor,
                  token,
                  _checkActive,
                );
                if (work == null) break;
                await work;
                _checkActive(token);
              }
            }
            _step();
            if (batch.elapsedMicroseconds >= foregroundBudgetUs) {
              if (pauseNeighbor == null) {
                await Future<void>.delayed(Duration.zero);
              } else {
                await pauseNeighbor(inParagraph: false);
              }
              batch.reset();
            }
          }
          trace?.details.addAll({
            'pages': _pageCount,
            'complete': _complete,
            'measuredBlocks': _source.values.length,
            'maxStepUs': _maxStepUs,
            'measureUs': _source.measureUs - startMeasureUs,
            'checkpointEncodeUs': _source.encodeUs - startEncodeUs,
            'stepUs': _stepUs - startStepUs,
          });
          if (_complete || _pages.length - _savedPages >= 48) _saveCheckpoint();
          return snapshot;
        } finally {
          _source.deferCheckpointEncoding = false;
          trace?.finish();
        }
      });
    } finally {
      _foreground--;
    }
  }

  /// 连翻期间空闲补排可能一直暂停。只用已测完的行，最多补到当前页后四页。
  /// 仍有段落待测或前台已经接手时，不在这里继续排版。
  Future<void> fillMeasuredTail(ChapterLayout shown, int page) async {
    if (isDisposed ||
        _complete ||
        _failure != null ||
        _foreground != 0 ||
        _txtWindowCount != 0 ||
        _vertical != null ||
        _pageCount > page + 4 ||
        !_source._exhausted ||
        !shown.samePageAs(snapshot, page)) {
      return;
    }
    final source = _source;
    await _serial(() async {
      if (isDisposed ||
          _complete ||
          _foreground != 0 ||
          !identical(source, _source) ||
          _pageCount > page + 4) {
        return;
      }
      final count = _pageCount;
      final batch = Stopwatch()..start();
      try {
        while (!_complete && _pageCount <= page + 4) {
          _step();
          if (batch.elapsedMicroseconds >= 1500) break;
        }
        if (_complete) _saveCheckpoint();
        if ((_complete || _pageCount > count) && _events.hasListener) {
          _events.add(snapshot);
        }
      } catch (error) {
        // 同空闲补排，保留已显示页。实际需要后续页时再报告失败。
        if (error is! LayoutCancelled) _failure = error;
      }
    });
  }

  void resumeBackground() {
    _wantBackground = true;
    if (_background || (_complete && _checkpointLimit == 0) || isDisposed) {
      return;
    }
    _background = true;
    unawaited(_pump());
  }

  void pauseBackground() {
    _wantBackground = false;
    _timer?.cancel();
    if (_wake?.isCompleted == false) _wake!.complete();
  }

  void dispose({
    LayoutCancellationReason reason = LayoutCancellationReason.taskDisposed,
  }) {
    if (isDisposed) return;
    _disposalReason = reason;
    _sectionStyles?.clear();
    discardNextSection();
    // 正在异步加载补字时，等当前段离开塑形代码后再释放原生字体。
    if (_vertical != null || verticalSections) {
      unawaited(
        _flight.whenComplete(() {
          _vertical?.restart?.save(force: true);
          _vertical?.close();
          for (final old in _verticalWindows.values) {
            old.pager.restart?.save(force: true);
            old.pager.close();
          }
          _verticalWindows.clear();
        }),
      );
    }
    paragraphs?.dispose();
    pauseBackground();
    unawaited(_events.close());
  }
}
