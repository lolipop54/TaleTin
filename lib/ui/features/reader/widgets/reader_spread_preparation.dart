part of '../views/reader_view.dart';

// 双页只预排相邻页面。竖排连滚还准备下一屏所需的图片和纸色。
typedef _AheadSpread = ({_SpreadPair pair, List<PreparedPage>? pages});

extension _SpreadPreparation on _ReaderSpreadAreaState {
  Object _pageRequest(
    SpreadPageRef focus, {
    Locator? anchor,
    ImageSide? imageSide,
  }) => (
    widget.settings.pictures,
    focus.layout.page(focus.pageIndex),
    focus.layout.options.layoutSignature,
    widget.settings.pictures == null ? anchor : imageSide,
    widget.settings.theme,
    _barCache,
    _size,
  );

  Future<_SpreadPair> _pairFrom(
    SpreadPageRef target, {
    ImageSide? imageSide,
  }) async {
    if (widget.continuous) return _stripFrom(target);
    final pictures = widget.settings.pictures;
    final pages = pictures == null
        ? await _reader.pagesAround(target)
        : await _picturePair(target, pictures);
    final left = pages.left;
    final right = pages.right;
    final leftTask = left.layout.task;
    final releaseLeft = leftTask?.retainForDisplay();
    try {
      final rightTask = right?.layout.task;
      // 跨章时右页有自己的排版任务，下一次前翻会从它继续查页。
      final releaseRight = identical(leftTask, rightTask)
          ? null
          : rightTask?.retainForDisplay();
      return (
        strip: const <_StripPart>[],
        pictures: pictures,
        imageSide: pictures?.sideAt(
          pictures.index.byId[left.layout.chapterId]!,
          saved: imageSide,
          spread: widget.settings.settings.spreadEnabled,
        ),
        left: left,
        right: right,
        releaseLayouts: () {
          releaseLeft?.call();
          releaseRight?.call();
        },
      );
    } catch (_) {
      releaseLeft?.call();
      rethrow;
    }
  }

  void _clearTarget() {
    _targetGeneration++;
    _targetJob = null;
    _targetForward = null;
    _target?.releaseLayouts();
    _target = null;
    for (final page in _targetMaterials) {
      page.dispose();
    }
    _targetMaterials = [];
  }

  Future<bool> _loadTarget(bool forward, int token) async {
    bool current() => mounted && token == _targetGeneration;
    const superseded = LayoutCancelled(
      LayoutCancellationReason.requestSuperseded,
    );
    final ready = await _takeAhead(forward);
    final next =
        ready?.pair ??
        (current()
            ? await _traceSpreadStep(
                'spread.resolve-page',
                () => _resolve(forward),
              )
            : null);
    var adopted = false;
    try {
      // 被新页面替换的准备请求不能作为已到书首或书末的依据。
      if (!current()) {
        for (final page in ready?.pages ?? const <PreparedPage>[]) {
          page.dispose();
        }
        throw superseded;
      }
      if (next == null) return false;
      final materials =
          ready?.pages ??
          await _traceSpreadStep<List<PreparedPage>>(
            'spread.prepare-pages',
            () => _load(next),
          );
      if (!current()) {
        for (final page in materials) {
          page.dispose();
        }
        throw superseded;
      }
      _target = next;
      _targetMaterials = materials;
      adopted = true;
      return true;
    } finally {
      if (!adopted) next?.releaseLayouts();
    }
  }

  Future<_SpreadPair?> _resolve(bool forward, {_SpreadPair? from}) async {
    final pair = from ?? _pair;
    if (pair == null) return null;
    // 竖排连滚每次只移出第一段，当前第二段就是下一屏的起点。
    if (widget.continuous && forward) {
      final next = pair.right;
      return next == null ? null : _pairFrom(next);
    }
    // 同图换侧复用章节和像素，前后翻、预读、自动扫描共用同一个顺序。
    final half = pair.pictures?.within(pair.shownSide, forward);
    if (half != null) return _pairFrom(pair.left, imageSide: half);
    final edge = forward ? pair.right ?? pair.left : pair.left;
    final adjacent = await _reader.adjacentSpreadPage(edge, forward);
    return adjacent == null
        ? null
        : _pairFrom(
            adjacent,
            imageSide: forward ? pair.pictures?.first : pair.pictures?.last,
          );
  }

  bool get _preparesAdjacentSpread {
    final effect = widget.settings.settings.pageTurnEffect;
    return widget.settings.pictures != null ||
        effect == PageTurnEffect.curl ||
        effect == PageTurnEffect.inkWash;
  }

  FoldFrames _prepareInkSpread(_SpreadPair current, _SpreadPair target) {
    final paper = widget.settings.theme.background;
    final raster = FoldFrames.canRasterInkWash(
      _size,
      MediaQuery.devicePixelRatioOf(context),
      paper,
    );
    // 缓存按整组取图。高分屏超过纹理预算时只记录目标图文，按逻辑坐标直接画。
    return FoldFrames.inkWash(
      paper: paper,
      bookEdges: widget.settings.settings.bookEdges,
      spreadPaper: widget.settings.settings.spreadEnabled,
      footerTarget: target.right ?? target.left,
      texture: raster
          ? InkWashPaper(
              _image(current, _materials, current: true),
              _image(target, _targetMaterials, current: false),
              paper,
            )
          : null,
      drawing: raster
          ? null
          : _recordPair(
              target,
              _targetMaterials,
              current: false,
              pixelRatio: 1,
            ),
    );
  }

  // 双页在松手后从落页往前找，竖排连滚在接近接缝时从当前纸面找。
  // 同一时刻只保留一个方向。反向或定位后，过期的图像和排版一起释放。
  void _prepareAhead(PageTurnDirection direction) {
    final origin = widget.continuous ? _pair : _target;
    if (origin == null) return;
    final forward = direction == PageTurnDirection.forward;
    if (_aheadOrigin == origin && _aheadForward == forward) return;
    _discardAhead();
    _aheadOrigin = origin;
    _aheadForward = forward;
    _ahead = Future<_AheadSpread?>.delayed(Duration.zero, () async {
      if (!mounted || _aheadOrigin != origin || _aheadForward != forward) {
        return null;
      }
      final job = _ahead;
      try {
        final pair = await _resolve(forward, from: origin);
        if (pair == null) return null;
        // 接缝可能已接手这次请求，或反向手势已取消。此时交给接手方
        // 正常加载或释放，避免再为过期请求解码图片。
        if (!mounted ||
            (!widget.continuous && pair.pictures == null) ||
            !identical(job, _ahead)) {
          return (pair: pair, pages: null);
        }
        try {
          final pages = await _load(pair);
          return (pair: pair, pages: pages);
        } catch (_) {
          pair.releaseLayouts();
          rethrow;
        }
      } on LayoutCancelled {
        return null;
      } catch (error) {
        // 只丢弃预读结果。真正翻到此处时由正常读取流程重试并处理错误。
        traceTurn('spread lookahead discarded: ${error.runtimeType}');
        return null;
      }
    });
  }

  Future<_AheadSpread?>? _takeAhead(bool forward) {
    if (_aheadOrigin != _pair || _aheadForward != forward) {
      _discardAhead();
      return null;
    }
    final job = _ahead;
    _aheadOrigin = null;
    _ahead = null;
    return job;
  }

  void _discardAhead() {
    unawaited(
      _ahead?.then((ready) {
        ready?.pair.releaseLayouts();
        for (final page in ready?.pages ?? const <PreparedPage>[]) {
          page.dispose();
        }
      }),
    );
    _ahead = null;
    _aheadOrigin = null;
  }

  ui.Image _image(
    _SpreadPair pair,
    List<PreparedPage> materials, {
    required bool current,
  }) {
    final key = _spreadImageKey(pair, materials, current: current);
    final cached = _spreadImages[key];
    if (cached != null) return cached.clone();
    final picture = _recordPair(pair, materials, current: current);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    try {
      return picture.toImageSync(
        (_size.width * ratio).ceil(),
        (_size.height * ratio).ceil(),
      );
    } finally {
      picture.dispose();
    }
  }

  ui.Picture _recordPair(
    _SpreadPair pair,
    List<PreparedPage> materials, {
    required bool current,
    double? pixelRatio,
  }) {
    final recorder = ui.PictureRecorder();
    final ratio = pixelRatio ?? MediaQuery.devicePixelRatioOf(context);
    final canvas = Canvas(recorder)..scale(ratio);
    _paintPair(canvas, _size, pair, materials, current: current);
    return recorder.endRecording();
  }

  // 刚翻过的漫画页仍是另一侧的相邻页，反向翻页可以接走原图。
  // 定位、切换布局或退出时同当前页一起失效，不延长旧书的资源生命周期。
  void _dropReturnPicture() {
    final old = _returnPicture;
    _returnPicture = null;
    if (old == null) return;
    old.pair.releaseLayouts();
    for (final page in old.pages) {
      page.dispose();
    }
  }

  Future<bool> _prepareTarget(PageTurnDirection direction) {
    _forward = direction == PageTurnDirection.forward;
    return _targetFor(_forward);
  }

  Future<bool> _targetFor(bool forward) {
    if (_targetForward == forward &&
        _targetJob != null &&
        (_moving ||
            _targetMaterials.every(
              (page) => page.picturesCurrent(page.page),
            ))) {
      return _targetJob!;
    }
    // 提前排好的双页可能恰好有插图下载完。开始动画前先接住本地像素。
    _clearTarget();
    _targetForward = forward;
    final old = _returnPicture;
    if (old != null &&
        old.forward == forward &&
        identical(_pair?.pictures, old.pair.pictures)) {
      _discardAhead();
      _returnPicture = null;
      _target = old.pair;
      _targetMaterials = old.pages;
      return _targetJob = Future.value(true);
    }
    final token = _targetGeneration;
    // 松手和空闲预读要等同一份双页。失败后允许下一次手势重新准备。
    return _targetJob = _loadTarget(forward, token).whenComplete(() {
      if (token == _targetGeneration && _target == null) _targetJob = null;
    });
  }

  Object? _spreadImageKey(
    _SpreadPair pair,
    List<PreparedPage> materials, {
    required bool current,
  }) {
    final right = pair.right;
    // 漫画单页和跨页都能复用。书签、时间、页码或显示尺寸变化必须重新绘制。
    if (pair.pictures != null) {
      if (materials.any((page) => page.archiveFrame == null)) return null;
      return (
        materials,
        pair.pictures,
        pair.shownSide,
        _pictureInfo(pair, current).paintingKey,
        widget.settings.theme,
        _size,
        MediaQuery.devicePixelRatioOf(context),
      );
    }
    if (right == null ||
        (current &&
            ref.read(searchMenuAppearanceProvider(widget.bookId)) != null)) {
      return null;
    }
    final left = _canvas(pair.left, 0, current: current, spread: pair);
    final other = _canvas(right, 1, current: current, spread: pair);
    for (final page in [left, other]) {
      if (pictureSlots(page).isNotEmpty ||
          page.selectionRects.isNotEmpty ||
          page.selectionHandles.isNotEmpty ||
          page.highlights.isNotEmpty ||
          page.thoughtMarkers.isNotEmpty ||
          page.speechRects.isNotEmpty) {
        return null;
      }
    }
    return (
      materials,
      pair.left.layout.page(pair.left.pageIndex),
      right.layout.page(right.pageIndex),
      left.information?.paintingKey,
      other.information?.paintingKey,
      widget.settings.theme,
      widget.settings.settings.bookEdges,
      _size,
      MediaQuery.devicePixelRatioOf(context),
    );
  }

  Future<void> _rasterSpread(
    _SpreadPair pair,
    List<PreparedPage> materials, {
    required bool current,
    required int token,
  }) async {
    if (materials.any((page) => page.hasFailedImages)) return;
    final key = _spreadImageKey(pair, materials, current: current);
    if (key == null) return;
    // 命中时刷新顺序，新的邻页不能挤掉刚从邻页变为当前页的画面。
    final ready = _spreadImages.remove(key);
    if (ready != null) {
      _spreadImages[key] = ready;
      return;
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final width = (_size.width * ratio).ceil(),
        height = (_size.height * ratio).ceil();
    if (width * height * 4 > PageRasterCache.maxPageBytes) return;
    final picture = _recordPair(pair, materials, current: current);
    try {
      final image = await picture.toImage(width, height);
      if (!mounted || token != _targetGeneration) {
        image.dispose();
        return;
      }
      _spreadImages.remove(key)?.dispose();
      _spreadImages[key] = image;
      final capacity =
          pair.pictures != null &&
              width * height * 12 <= PageRasterCache.defaultBudgetBytes
          ? 3
          : 2;
      while (_spreadImages.length > capacity) {
        _spreadImages.remove(_spreadImages.keys.first)!.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  void _scheduleSpreadPreparation() {
    _idlePreparation?.cancel();
    final pair = _pair;
    if (pair != null && widget.continuous) {
      // 只预热已加载的邻段。滚动中不额外排版，也不生成整页位图。
      final materials = _materials;
      _idlePreparation = Timer(const Duration(milliseconds: 100), () async {
        for (final ready in materials) {
          if (!mounted ||
              !widget.continuous ||
              !identical(materials, _materials) ||
              _strip.loading ||
              _moving ||
              !isReady) {
            return;
          }
          final page = ready.page;
          await _text.warm(
            page.layout,
            page.pageIndex,
            page.theme,
            page.cssBackground == null ? null : ready.backdrop,
            MediaQuery.devicePixelRatioOf(context),
            ready.prepareText,
          );
          await Future<void>.delayed(Duration.zero);
        }
      });
      return;
    }
    if (pair == null || !_preparesAdjacentSpread) {
      return;
    }
    if (pair.pictures != null &&
        widget.settings.settings.pageTurnEffect == PageTurnEffect.curl) {
      unawaited(PageCurlTexture.warmUp());
    }
    // 当前双页已交给绘制。下一轮事件就可以开始读邻页，无须再固定等一帧。
    _idlePreparation = Timer(Duration.zero, () async {
      if (!mounted || _pair != pair || _moving || !isReady) return;
      try {
        final job = _targetFor(_forward), token = _targetGeneration;
        final available = await job;
        if (!mounted ||
            token != _targetGeneration ||
            _moving ||
            _pair != pair) {
          return;
        }
        if (pair.pictures != null &&
            widget.settings.settings.pageTurnEffect == PageTurnEffect.none) {
          return;
        }
        await _rasterSpread(pair, _materials, current: true, token: token);
        if (!mounted ||
            token != _targetGeneration ||
            _moving ||
            !available ||
            _target == null) {
          return;
        }
        await _rasterSpread(
          _target!,
          _targetMaterials,
          current: false,
          token: token,
        );
        // 漫画连翻所需的第二组也在静止时准备，不在点翻的前几帧启动新解码。
        if (mounted &&
            pair.pictures != null &&
            !_moving &&
            token == _targetGeneration &&
            _pair == pair &&
            _target != null) {
          _prepareAhead(
            _forward ? PageTurnDirection.forward : PageTurnDirection.backward,
          );
        }
      } on LayoutCancelled {
        // 目录跳转或新视口已经接管。
      } catch (error, stack) {
        if (mounted && _pair == pair) {
          AppErrors.report(error, stack, operation: '预读相邻双页');
        }
      }
    });
  }

  Future<ScanPreparation> _prepareScan(_SpreadPair pair) async {
    final generation = _generation;
    final origin = _focusOf(pair)!;
    bool current() => mounted && generation == _generation && _pair == pair;
    final next = await _resolve(true);
    List<PreparedPage> materials = [];
    ui.Image? before;
    var adopted = false;
    void release() {
      if (adopted) return;
      for (final page in materials) {
        page.dispose();
      }
      next?.releaseLayouts();
    }

    try {
      if (!current()) throw StateError('双列排版已更新');
      if (next != null) materials = await _load(next);
      if (!current()) throw StateError('双列排版已更新');
      before = _image(pair, _materials, current: true);
      final after = next == null
          ? null
          : _image(next, materials, current: false);
      return ScanPreparation(
        ScanFrames(before, after),
        next == null
            ? null
            : () async {
                if (!current()) return;
                await _commitPreparedPair(
                  origin,
                  next.left,
                  imageSide: next.shownSide,
                );
                if (!current()) return;
                _presentPair(next, materials);
                adopted = true;
              },
        footerTarget: next?.right ?? next?.left,
        targetPage: next?.scanKey,
        onDispose: release,
      );
    } catch (_) {
      before?.dispose();
      release();
      rethrow;
    }
  }
}
