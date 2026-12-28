part of '../views/reader_view.dart';

/// 简化排版双页：两页共享会话和提交入口，每个纸面保留自己的排版与文字坐标。
class _ReaderSpreadArea extends ConsumerStatefulWidget {
  const _ReaderSpreadArea({
    super.key,
    required this.bookId,
    required this.session,
    required this.settings,
  });
  bool get continuous =>
      settings.settings.pageTurnEffect == PageTurnEffect.scroll;
  final String bookId;
  final ReaderSession session;
  final ReaderSettingsState settings;
  @override
  ConsumerState<_ReaderSpreadArea> createState() => _ReaderSpreadAreaState();
}

class _ReaderSpreadAreaState extends ConsumerState<_ReaderSpreadArea> {
  final _input = GlobalKey();
  final _pictureInput = TouchFrameSampling();
  final _pictureGallery = PictureGalleryOpener();
  final _strip = _StripPosition();
  final _text = PageTextCache();
  _SpreadPair? _pair, _target;
  ({_SpreadPair pair, List<PreparedPage> pages, bool forward})? _returnPicture;
  List<PreparedPage> _materials = [], _targetMaterials = [];
  Object? _request;
  Object? _landingRequest;
  bool _refreshPair = false;
  bool _waitingForPair = false;
  bool get _atPendingTail {
    final pair = _pair;
    return pair != null &&
        pair.right == null &&
        (_waitingForPair || !_reader.confirmsEnd(widget.session)) &&
        _strip.value >= stripTravel(pair.strip.first.width, _size.width, hasNext: false);
  }
  String? _viewport;
  int _generation = 0;
  int _targetGeneration = 0;
  bool _forward = true;
  bool? _targetForward;
  Future<bool>? _targetJob;
  _SpreadPair? _aheadOrigin;
  bool _aheadForward = true;
  Future<_AheadSpread?>? _ahead;
  final _spreadImages = <Object, ui.Image>{};
  Timer? _idlePreparation;
  bool _moving = false;
  StreamSubscription<int>? _upgrades;
  bool _updatingPhoto = false;
  void _replacePhoto(List<PreparedPage> pages) =>
      setState(() => _materials = pages);
  void _refreshPhotoPair() => setState(() => _refreshPair = true);
  bool _zoomed = false;
  bool _pullingBookmark = false;
  bool? _draggedSelectionEnd;
  Future<bool>? _startingSelection;
  int _selectionRequest = 0;
  void _selectionDragChanged(bool? end) =>
      setState(() => _draggedSelectionEnd = end);
  Size _size = Size.zero;
  double? _stableHeight;
  late final ReaderSessionNotifier _presenter;
  final _presentationOwner = Object();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _text.setPixelRatio(MediaQuery.devicePixelRatioOf(context));
  }

  @override
  void initState() {
    super.initState();
    // 分页漫画点击无需等触点插值；滚动页和其他格式仍然沿用原采样窗口。
    if (widget.settings.pictures != null &&
        !widget.continuous &&
        defaultTargetPlatform == TargetPlatform.android) {
      _pictureInput.acquire(enabled: false);
    }
    _text.continuous = widget.continuous;
    if (widget.settings.pictures?.index.incomplete == true) {
      _upgrades = widget.settings.pictures?.index.upgraded.listen(
        (_) => _updatePhoto(),
      );
    }
    _strip.addListener(_syncStripBars);
    if (widget.settings.settings.pageTurnEffect == PageTurnEffect.inkWash) {
      unawaited(InkWashReveal.warmUp());
    }
    _presenter = ref.read(readerSessionProvider(widget.bookId).notifier);
    _presenter.attachVisualPresenter(_presentationOwner);
    ReaderTurnStateDiagnostics.attach(
      this,
      'simplifiedSpread',
      _turnState,
      observeStalls: true,
    );
  }

  @override
  void didUpdateWidget(_ReaderSpreadArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.continuous != oldWidget.continuous) _discardAhead();
    if (!identical(oldWidget.session.chapters, widget.session.chapters)) {
      // 竖排末段可能已经有后续内容，PDF 实测扫描页还会改变左右配对。
      // 手势结束前保留当前纸面，避免在两页之间切换依据。
      _discardAhead();
      final tail = oldWidget.session.chapters.last;
      final showsTail = _pair?.left.layout.chapterId == tail.id ||
          _pair?.right?.layout.chapterId == tail.id;
      if (widget.session.book.format == BookFormat.pdf ||
          showsTail &&
              (oldWidget.session.chapters.length != widget.session.chapters.length ||
                  widget.session.book.format == BookFormat.txt &&
                      tail.textLength != widget.session.chapters.last.textLength)) {
        _refreshPair = true;
      }
    }
    _text.continuous = widget.continuous;
    if (oldWidget.settings.settings.pageTurnEffect !=
        widget.settings.settings.pageTurnEffect) {
      if (widget.settings.settings.pageTurnEffect == PageTurnEffect.inkWash) {
        unawaited(InkWashReveal.warmUp());
      }
      _scheduleSpreadPreparation();
    }
  }

  Map<String, Object?> _turnState() {
    final left = _pair?.left;
    return {
      'chapter': widget.session.chapterIndex,
      'page': widget.session.pageIndex,
      'displayedPage': left?.pageIndex,
      'pageMatches': _focusOf(_pair) != null,
      'viewportMatches': left?.layout.options.layoutSignature == _viewport,
      'materialsReady': _materials.isNotEmpty,
      'inputAllowed': isReady,
      'moving': _moving,
      'generation': _generation,
    };
  }

  Future<T> _traceSpreadStep<T>(String stage, Future<T> Function() action) =>
      ReaderTurnStateDiagnostics.step(
        stage,
        action,
        observeStalls: true,
        owner: this,
      );

  SpreadPageRef? _focusOf(_SpreadPair? pair) {
    if (pair == null || pair.shownSide != widget.session.pictureSide) {
      return null;
    }
    for (final page in [pair.left, ?pair.right]) {
      if (page.layout.samePageAs(
        widget.session.layout,
        page.pageIndex,
        widget.session.pageIndex,
      )) {
        return page;
      }
    }
    return null;
  }

  bool get isReady =>
      identical(_pair?.pictures, widget.settings.pictures) &&
      _focusOf(_pair) != null &&
      _materials.isNotEmpty &&
      _pair!.left.layout.options.layoutSignature == _viewport;
  ReaderSessionNotifier get _reader =>
      ref.read(readerSessionProvider(widget.bookId).notifier);
  Future<void> turn(bool forward, {bool allowRapid = false}) =>
      widget.continuous
      ? _stripStep(forward)
      : PageTurnArea.turn(_input, forward, allowRapid: allowRapid);
  @override
  void dispose() {
    _upgrades?.cancel();
    _pictureInput.release();
    ReaderTurnStateDiagnostics.detach(this);
    _generation++;
    _idlePreparation?.cancel();
    for (final image in _spreadImages.values) {
      image.dispose();
    }
    _spreadImages.clear();
    _presenter.detachVisualPresenter(_presentationOwner);
    _strip.dispose();
    _text.dispose();
    _pair?.releaseLayouts();
    _dropReturnPicture();
    _discardAhead();
    _clearTarget();
    for (final page in _materials) {
      page.dispose();
    }
    super.dispose();
  }

  PaperBarCache? _barCache;

  // 读正文时界面可能仍在显示旧位置，保存进度时会话已指向新位置。
  // 两种重建都沿用准备好的双页。真正的跳转或版式变化仍会重新准备。
  Future<void> _commitPreparedPair(
    SpreadPageRef origin,
    SpreadPageRef next, {
    ImageSide? imageSide,
  }) async {
    final request = _pageRequest(next, imageSide: imageSide);
    _landingRequest = request;
    try {
      await _reader.commitSpreadPage(
        origin,
        next,
        continuous: widget.continuous,
        imageSide: imageSide,
      );
    } catch (_) {
      // 进度可能已经发布；让正常的显示流程在保存失败后也能接手该页。
      if (mounted) setState(() {});
      rethrow;
    } finally {
      if (_landingRequest == request) _landingRequest = null;
    }
  }

  void _prepare(SpreadPageRef focus) {
    final side = widget.session.pictureSide;
    final key = _pageRequest(
      focus,
      anchor: widget.session.spreadTarget,
      imageSide: side,
    );
    if (_landingRequest == key || (!_refreshPair && _request == key)) return;
    if (_refreshPair && (_moving || _zoomed)) return;
    final refresh = _refreshPair;
    _refreshPair = false;
    _waitingForPair = refresh;
    _landingRequest = null;
    _request = key;
    _dropReturnPicture();
    _discardAhead();
    _clearTarget();
    final generation = ++_generation;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || generation != _generation) return;
      _SpreadPair? prepared;
      try {
        if (!refresh && !widget.continuous &&
            identical(_pair?.pictures, widget.settings.pictures) &&
            _focusOf(_pair) != null &&
            _materials.isNotEmpty &&
            _materials.first.page.theme == widget.settings.theme &&
            (_barCache == null ||
                _surface(_size, _materials).colors(_barCache!) != null) &&
            _pair!.left.layout.options.layoutSignature == _viewport) {
          _reader.confirmSimplifiedPage(focus.layout, focus.pageIndex);
          _publishVisible();
          _scheduleSpreadPreparation();
          return;
        }
        final pair = await BookOpeningDiagnostics.measure(
          widget.bookId,
          'reader.layout_spread',
          () => _pairFrom(focus, imageSide: side),
          isFailure: (error) => error is! LayoutCancelled,
        );
        prepared = pair;
        if (!mounted || generation != _generation) return;
        final pages = await BookOpeningDiagnostics.measure(
          widget.bookId,
          'reader.prepare_spread_resources',
          () => _load(pair),
        );
        if (!mounted || generation != _generation) {
          for (final p in pages) {
            p.dispose();
          }
          return;
        }
        final old = _materials;
        final oldPair = _pair;
        setState(() {
          _pair = pair;
          _zoomed = false;
          _materials = pages;
          if (widget.continuous) _restoreStrip(pair);
        });
        prepared = null;
        oldPair?.releaseLayouts();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final p in old) {
            p.dispose();
          }
          if (!mounted || generation != _generation) return;
          _reader.confirmSimplifiedPage(focus.layout, focus.pageIndex);
          _publishVisible();
          focus.layout.resumeBackground();
          _scheduleSpreadPreparation();
        });
      } on LayoutCancelled {
        if (mounted && generation == _generation) {
          _refreshPair = refresh;
          setState(() => _request = null);
        }
      } catch (error, stack) {
        AppErrors.report(error, stack, operation: '准备横屏双页失败');
      } finally {
        if (generation == _generation) _waitingForPair = false;
        prepared?.releaseLayouts();
      }
    });
  }

  void _publishVisible() {
    if (_upgrades != null) _updatePhoto();
    final pair = _pair;
    if (pair != null && !widget.continuous) {
      _reader.rememberShownSpread((left: pair.left, right: pair.right));
      ref.read(visibleSpreadProvider(widget.bookId).notifier).show([
        pair.left,
        ?pair.right,
      ]);
    }
  }

  void _presentPair(_SpreadPair next, List<PreparedPage> materials) {
    _targetGeneration++;
    _targetForward = null;
    _targetJob = null;
    final old = _materials;
    final oldPair = _pair;
    setState(() {
      _pair = next;
      _materials = materials;
      _zoomed = false;
      _moving = false;
      _request = _pageRequest(next.left, imageSide: next.shownSide);
    });
    _dropReturnPicture();
    final keepOld =
        oldPair != null &&
        oldPair.pictures != null &&
        identical(oldPair.pictures, next.pictures) &&
        old.isNotEmpty &&
        old.every((page) => page.archiveFrame != null);
    if (keepOld) {
      _returnPicture = (pair: oldPair, pages: old, forward: !_forward);
    } else {
      oldPair?.releaseLayouts();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final watch = widget.continuous ? StripTimings.begin() : null;
      if (!keepOld) {
        for (final page in old) {
          page.dispose();
        }
      }
      StripTimings.finish('release', watch);
      if (!mounted || _pair != next) return;
      _reader.confirmSimplifiedPage(next.left.layout, next.left.pageIndex);
      _publishVisible();
      _scheduleSpreadPreparation();
      ReaderTurnStateDiagnostics.record('spread.page-presented', {
        'page': next.left.pageIndex,
        'generation': _generation,
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    _barCache = PaperBarScope.of(context);
    // 双列正文持有可见页记录，稍后打开听书面板也能直接拿到已上屏的左页。
    ref.watch(visibleSpreadProvider(widget.bookId).notifier);
    _pullingBookmark = BookmarkPullScope.activeOf(context);
    ref.watch(annotationsProvider(widget.bookId));
    ref.watch(readerHighlightsProvider(widget.bookId));
    ref.watch(bookmarksProvider(widget.bookId));
    ref.watch(listeningViewStateProvider);
    final state = ref.watch(readerProvider);
    if (isReady && _reader.annotationTarget != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && isReady) _reader.completeAnnotationLanding();
      });
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        if (MediaQuery.viewInsetsOf(context).bottom == 0) {
          _stableHeight = _size.height;
        }
        _size = Size(_size.width, _stableHeight ?? _size.height);
        final settings = widget.settings.settings;
        final info = readerInformation(
          context,
          ref,
          widget.session,
          settings,
          widget.settings.theme,
          widget.session.chapterIndex,
          widget.session.chapterProgress,
        );
        if (widget.continuous) return _buildStrip(info.top, info.bottom, state);
        final single =
            widget.settings.pictures != null && !settings.spreadEnabled;
        final half = Size(single ? _size.width : _size.width / 2, _size.height);
        final leaf = spreadLeafBounds(half, 0, edges: settings.bookEdges);
        final margins = settings.pageMargins;
        final horizontal = margins.left + margins.right;
        final vertical = margins.top + margins.bottom;
        final spine = settings.bookEdges ? bookSpineWidth : 0.0;
        final artworkInset =
            horizontal / 2 + spine - (half.width - leaf.width) / 2;
        final options = LayoutOptions(
          spreadViewport: !single,
          cssDark: widget.settings.theme.isNight,
          paperBottomInset: info.bottom + margins.bottom,
          paperInset: Offset(artworkInset, info.top + margins.top),
          pageInk: (
            primary: widget.settings.theme.primary,
            secondary: widget.settings.theme.secondary,
          ),
          settings: settings,
          textScaler: MediaQuery.textScalerOf(context),
          // 只有 TXT 补章题和短横线；EPUB／MOBI／AZW3 按原书内容与样式排。
          insertChapterTitle: widget.session.book.format == BookFormat.txt,
          spreadDocumentChapters:
              widget.session.book.format.usesOriginalWebView,
          contentSize: Size(
            single
                ? math.max(1, _size.width - horizontal - 2 * spine)
                : spreadTextWidth(_size.width, margins, settings.bookEdges),
            math.max(1, _size.height - info.top - info.bottom - vertical),
          ),
        );
        if (_viewport != options.layoutSignature) {
          _viewport = options.layoutSignature;
          if (readerTurnStateDiagnosticsEnabled) {
            ReaderTurnStateDiagnostics.record('spread.viewport', {
              'width': options.contentWidth,
              'height': options.contentHeight,
            });
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _reader.applyViewport(options);
          });
        }
        final layout = widget.session.layout;
        // 设置先送达时，会话可能仍指向滚动视窗。旧画面由显示交接层持有。
        if (!widget.session.scrolling &&
            layout != null &&
            layout.pageCount > 0 &&
            layout.options.layoutSignature == _viewport &&
            ref.read(annotationsProvider(widget.bookId)).hasValue) {
          _prepare((layout: layout, pageIndex: widget.session.pageIndex));
        }
        final pair = _pair;
        if (pair == null) return const SizedBox.expand();
        final pages = _materials;
        final cache = _barCache;
        if (cache != null && pages.isNotEmpty) {
          final colors = _surface(_size, pages).colors(cache);
          if (colors != null) cache.show(colors);
        }
        final effect = settings.pageTurnEffect;
        Widget page = GestureDetector(
          onLongPressStart: pair.pictures != null
              ? null
              : (event) {
                  _startingSelection = _select(event.localPosition);
                },
          onLongPressMoveUpdate: pair.pictures != null
              ? null
              : (event) {
                  if (event.offsetFromOrigin.distance > kSelectionDragSlop) {
                    _select(event.localPosition, extend: true);
                  }
                },
          child: PageTurnArea(
            orderDragSamples: true,
            deferBookFontRefresh: true,
            key: _input,
            reverseReading: pair.rightFirst,
            spread: !single && effect == PageTurnEffect.curl,
            effect: effect,
            animationDurationMs: ref.watch(pageTurnDurationProvider),
            leftTapNextPage: ref.watch(leftTapNextPageProvider),
            fastTurnAllowed: () =>
                ref.read(readerProvider).allowsRapidPageTurns &&
                !ReaderDisplayTransition.isCovering(context),
            slideImages: true,
            pictureBook: pair.pictures != null,
            inputAllowed: () => isReady && !_zoomed,
            inputRevision: (settings, _viewport, pair.pictures),
            currentPage: pageWithRemotePictures(
              CustomPaint(
                painter: _SpreadPainter(
                  (c, s) => _paintPair(
                    c,
                    s,
                    pair,
                    pages,
                    current: true,
                    paintRemote: false,
                  ),
                ),
              ),
              [for (final material in pages) material.page],
              materials: pages,
              spread: true,
            ),
            previousPage: null,
            nextPage: null,
            turnId: (
              pair.shownSide,
              pair.left.layout.page(pair.left.pageIndex),
              pair.left.pageIndex,
            ),
            onManualStart: () => unawaited(
              ref
                  .read(automaticReadingProvider(widget.bookId).notifier)
                  .discard(),
            ),
            onTapIntercept: _tap,
            onCenterTap: () => ref
                .read(automaticReadingProvider(widget.bookId).notifier)
                .centerTap(),
            resolvePage: (direction) async => await _prepareTarget(direction)
                ? const SizedBox.expand()
                : null,
            prepareFold: (direction) async {
              final target = _target;
              if (target == null) return null;
              if (effect == PageTurnEffect.inkWash) {
                return _prepareInkSpread(pair, target);
              }
              final before = _image(pair, _materials, current: true);
              final after = _image(target, _targetMaterials, current: false);
              final backward =
                  (direction == PageTurnDirection.backward) != pair.rightFirst;
              final paper = widget.settings.theme.background;
              return !single && effect == PageTurnEffect.curl
                  ? FoldFrames.spread(
                      before,
                      after,
                      _size,
                      backward: backward,
                      paper: paper,
                      footerTarget: target.right ?? target.left,
                      edges: settings.bookEdges,
                      keepCurrentEdges: true,
                    )
                  : FoldFrames.images(
                      before,
                      after,
                      _size,
                      backward: backward,
                      paper: paper,
                      bookEdges:
                          settings.bookEdges && effect == PageTurnEffect.cover,
                      spreadPaper: !single,
                      keepCurrentEdges: true,
                      footerTarget: target.right ?? target.left,
                    );
            },
            onRepeatTap: pair.pictures == null ? null : _prepareAhead,
            onSettling: (direction) {
              if (!mounted) return;
              // 没有选文菜单要收起时，燃烬只需推进自己的绘制层。
              // 点击、预读和自动翻页都会在回调里直接读取 _moving。
              if ((pair.pictures != null || effect == PageTurnEffect.inkWash) &&
                  ref.read(readerProvider).selection == null) {
                _moving = true;
              } else {
                setState(() => _moving = true);
              }
              if (_preparesAdjacentSpread && pair.pictures == null) {
                _prepareAhead(direction);
              }
            },
            onGestureFinished: () {
              if (!mounted) return;
              _discardAhead();
              _clearTarget();
              setState(() => _moving = false);
              _scheduleSpreadPreparation();
            },
            onTurn: (direction) async {
              // 无动画时翻页控件直接提交，仍须先准备好目标的两列。
              if (effect == PageTurnEffect.none) {
                await _prepareTarget(direction);
              }
              if (!mounted || !isReady || _pair != pair) return false;
              final next = _target;
              if (next == null) {
                if (direction == PageTurnDirection.forward &&
                    !_reader.confirmsEnd(widget.session)) {
                  _reader.retryScan();
                  return false;
                }
                ref
                    .read(readerProvider.notifier)
                    .showNotice(
                      direction == PageTurnDirection.forward
                          ? '已经是最后一页了'
                          : '已经是第一页了',
                    );
                return false;
              }
              final origin = _focusOf(pair);
              if (origin == null) return false;
              await _traceSpreadStep(
                'spread.manual-reading',
                _reader.beginManualReading,
              );
              if (!mounted || _target != next || _pair != pair) return false;
              await _traceSpreadStep(
                'spread.commit-page',
                () => _commitPreparedPair(
                  origin,
                  next.left,
                  imageSide: next.shownSide,
                ),
              );
              if (!mounted || _target != next) return false;
              final materials = _targetMaterials;
              _targetMaterials = [];
              _target = null;
              _presentPair(next, materials);
              return true;
            },
          ),
        );
        page = Stack(
          fit: StackFit.expand,
          children: [
            page,
            if (state.selection != null) ..._selectionLayers(pair, state),
          ],
        );
        if (readerUsesDesktopPanels) {
          final markers = <int, List<PageThoughtMarker>>{};
          page = ReaderLinkCursor(
            isLink: (point) {
              if (!isReady ||
                  _moving ||
                  state.controlsVisible ||
                  state.selection != null) {
                return false;
              }
              final hit = _hit(point);
              if (hit == null) return false;
              final (target, side) = hit;
              final local = point - _origin(target, side);
              return markers
                      .putIfAbsent(
                        side,
                        () =>
                            _canvas(target, side, current: true).thoughtMarkers,
                      )
                      .any(
                        (marker) => marker.rect.inflate(8).contains(local),
                      ) ||
                  readerPageLinkAt(target.layout, target.pageIndex, local);
            },
            child: page,
          );
        }
        page = ReaderLinkPress(
          bookId: widget.bookId,
          hit: (point) {
            if (!isReady ||
                _moving ||
                state.controlsVisible ||
                state.selection != null) {
              return null;
            }
            final hit = _hit(point);
            if (hit == null) return null;
            return readerLinkNearPoint(
              hit.$1.layout,
              hit.$1.pageIndex,
              point - _origin(hit.$1, hit.$2),
            )?.link;
          },
          child: page,
        );
        if (pair.pictures != null) {
          page = PictureZoom(
            key: ValueKey((
              pair.left.layout.chapterId,
              pair.shownSide,
              pair.pictures,
              _size,
            )),
            cancelMotion: () => PageTurnArea.cancelGesture(_input),
            detail: (scale) => _pictureDetail(pair, pages, scale),
            onImageHold:
                ref.watch(archiveImageViewingGestureProvider) ==
                    ImageViewingGesture.longPress
                ? (point) => _openPicture(point, hold: true)
                : null,
            onZoom: (zoomed) {
              _zoomed = zoomed;
              if (zoomed) {
                unawaited(
                  ref
                      .read(automaticReadingProvider(widget.bookId).notifier)
                      .discard(),
                );
              }
            },
            child: page,
          );
        }
        final numbered = pair.right ?? pair.left;
        return _ReaderCanvas(
          height: _size.height,
          // 整组只在两页都扫完后提交，手动翻页仍交给 PageTurnArea。
          child: BookPagePaper(
            session: widget.session,
            layout: numbered.layout,
            page: numbered.pageIndex,
            options: options,
            info: info,
            ready: isReady,
            enabled:
                pair.pictures == null &&
                info.visible &&
                ref.watch(showBookPagesProvider),
            child: AutomaticScanArea(
              bookId: widget.bookId,
              catalog: widget.session.chapters,
              canFinish: () => _reader.confirmsEnd(widget.session),
              page: (
                bookId: widget.bookId,
                contentVersion: widget.session.book.contentVersion,
                layout: (options.layoutSignature, widget.settings.theme),
                page: pair.scanKey,
              ),
              ready: () => isReady && !_moving && !_zoomed,
              vertical: pair.rightFirst,
              bounds: pair.pictures != null
                  ? Offset.zero & _size
                  : Offset(
                          pair.rightFirst && pair.right == null
                              ? _size.width / 2
                              : 0,
                          0,
                        ) &
                        (pair.right == null
                            ? Size(_size.width / 2, _size.height)
                            : _size),
              columns: pair.right == null ? 1 : 2,
              secondsPerColumn: !widget.settings.desktopColumns,
              paper: widget.settings.theme.background,
              line: widget.settings.theme.secondary,
              prepare: (_) => _prepareScan(pair),
              child: page,
            ),
          ),
        );
      },
    );
  }
}

class _SpreadPainter extends CustomPainter {
  _SpreadPainter(this.draw, {super.repaint});
  final void Function(Canvas, Size) draw;
  @override
  void paint(Canvas canvas, Size size) => draw(canvas, size);
  @override
  bool shouldRepaint(_SpreadPainter old) => true;
}
