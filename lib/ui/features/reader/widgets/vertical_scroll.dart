part of '../views/reader_view.dart';

/// 当前段和左侧下一段共用分页排好的列。位移只影响画面和命中，
/// 滚过一段后才交换内容，异步等待期间保留已有画面。
typedef _StripPart = ({
  SpreadPageRef page,
  double offset,
  double width,
  double art,
  double preceding,
});

class _StripPosition extends ValueNotifier<double> {
  _StripPosition() : super(0);
  StripDragTarget? motion;
  double pending = 0;
  bool loading = false;
  Timer? save;
  int revision = 0;
  final art = <String, Future<double?>>{};
  @override
  void dispose() {
    save?.cancel();
    super.dispose();
  }
}

extension _VerticalScroll on _ReaderSpreadAreaState {
  void _syncStripBars() {
    final pair = _pair, cache = _barCache;
    if (!mounted ||
        !widget.continuous ||
        cache == null ||
        pair == null ||
        pair.strip.isEmpty ||
        pair.strip.length != _materials.length) {
      return;
    }
    final i = stripPaperAtCenter(
      pair.strip.map((p) => p.offset + p.width),
      _strip.value + _size.width / 2,
    );
    final colors = _surface(_size, [_materials[i]]).colors(cache);
    if (colors != null && colors != cache.value) cache.show(colors);
  }

  Rect _stripBounds(_SpreadPair pair) {
    final info = _materials.first.page.information!;
    final options = pair.left.layout.options;
    final margins = options.settings.pageMargins;
    final edge = options.settings.bookEdges ? bookEdgeWidth : 0.0;
    final y = options.pageOrigin(_size, top: info.top, bottom: info.bottom).dy;
    return Rect.fromLTRB(
      margins.left + edge,
      y,
      _size.width - margins.right - edge,
      y + options.contentHeight,
    );
  }

  // 右边沿始终是本段起点。整段移出前，左侧可能已经露出多个短章。
  // 提前加载满一屏后继内容，避免交换段落时露出未准备好的区域。
  Future<_SpreadPair> _stripFrom(SpreadPageRef first) async {
    final parts = <_StripPart>[];
    final releases = <VoidCallback>[];
    final retained = <Object>{};
    void release() {
      for (final f in releases) {
        f();
      }
    }

    try {
      var offset = 0.0;
      SpreadPageRef? page = first;
      final screen = _size.width;
      final settings = first.layout.options.settings;
      final leaf = _wideStrip ? screen / 2 : screen;
      while (page != null) {
        final current = page;
        final task = current.layout.task;
        if (task != null && retained.add(task)) {
          releases.add(task.retainForDisplay());
        }
        final slice = current.layout.page(current.pageIndex)!;
        final layout = current.layout;
        final next = await _reader.adjacentSpreadPage(current, true);
        if (!mounted) throw const LayoutCancelled();
        final last = next?.layout.chapterId != layout.chapterId;
        final paper = chapterBackground(layout.content, layout.options);
        final v = slice.vertical;
        final singleImage =
            v == null || v.pieces.isEmpty && v.imageLeft == null;
        final em = layout.options.textScaler.scale(
          settings.fontSize.toDouble(),
        );
        var width = v?.scrollExtent(layout.contentSize.width, em) ?? leaf;
        // 同一列同时属于分页和滚动，末页第一列是天然共有的原文锚点。
        // 尾页保留其余纸面，普通正文只补章节间距。图页按整张纸衔接。
        var artWidth = 0.0, preceding = 0.0;
        if (paper?.backgroundImage != null &&
            paper?.backgroundImage?.style.size != '100% 100%') {
          final art = fullPageBackground(layout.content);
          final path = art?.imageUrl;
          if (path != null &&
              (art?.size == 'auto 100%' ||
                  art?.size == 'contain' ||
                  art?.size == 'cover') &&
              (last && current.pageIndex == 0 ||
                  chapterIsHeading(layout.content))) {
            final file = ref
                .read(chapterContentRepositoryProvider)
                .resourceAbsolutePath(
                  widget.bookId,
                  widget.session.book.contentVersion,
                  path,
                );
            final ratio = await _strip.art.putIfAbsent(
              file,
              () => paperImageAspect(File(file)),
            );
            if (!mounted) throw const LayoutCancelled();
            if (ratio != null && ratio * _size.height > leaf) {
              artWidth = ratio * _size.height;
              for (final previous in layout.pages) {
                if (previous.index >= current.pageIndex) break;
                preceding +=
                    previous.vertical?.scrollExtent(
                      layout.contentSize.width,
                      em,
                    ) ??
                    leaf;
                if (preceding >= artWidth) break;
              }
            }
          }
        }
        if (last && paper != null || singleImage) {
          width = stripTailWidth(leaf, artWidth, preceding);
        } else if (last) {
          width += em * settings.lineHeight * 2;
        }
        parts.add((
          page: current,
          offset: offset,
          width: width,
          art: artWidth,
          preceding: preceding,
        ));
        offset += width;
        if (offset - parts.first.width >= screen - .01) break;
        page = next;
      }
      return (
        left: first,
        right: parts.elementAtOrNull(1)?.page,
        pictures: null,
        imageSide: null,
        strip: parts,
        releaseLayouts: release,
      );
    } catch (_) {
      release();
      rethrow;
    }
  }

  Offset _stripOrigin(SpreadPageRef page, int side) {
    final bounds = _stripBounds(_pair!);
    return Offset(
      bounds.right -
          page.layout.contentSize.width +
          _strip.value -
          _pair!.strip[side].offset,
      bounds.top,
    );
  }

  int _stripSide(Offset point) {
    final distance = _stripBounds(_pair!).right + _strip.value - point.dx;
    return _pair!.strip.indexWhere(
      (part) => distance <= part.offset + part.width,
    );
  }

  void _restoreStrip(_SpreadPair pair) {
    _strip.revision++;
    _strip.save?.cancel();
    _strip.pending = 0;
    _strip.loading = false;
    final first = pair.left;
    final point = widget.session.spreadTarget;
    final pieces = first.layout.page(first.pageIndex)?.vertical?.pieces;
    final piece = pieces
        ?.where(
          (p) =>
              p.blockId == point?.blockId &&
              p.start <= point!.utf16Offset &&
              p.end > point.utf16Offset,
        )
        .firstOrNull;
    _strip.value = piece == null || piece == pieces?.firstOrNull
        ? 0
        : (first.layout.contentSize.width - piece.rect.right).clamp(
            0.0,
            stripTravel(
              pair.strip.first.width,
              _size.width,
              hasNext: pair.right != null,
            ),
          );
  }

  void _saveStrip() {
    _strip.save?.cancel();
    final pair = _pair;
    if (!mounted ||
        pair == null ||
        !isReady ||
        _strip.loading ||
        _focusOf(pair) != pair.left) {
      return;
    }
    final page = pair.left;
    final layout = page.layout;
    final slice = layout.page(page.pageIndex)!;
    final edge = layout.contentSize.width - _strip.value;
    final pieces = slice.vertical?.pieces;
    final piece =
        pieces?.where((p) => p.rect.center.dx <= edge).firstOrNull ??
        pieces?.lastOrNull;
    final block = piece == null
        ? null
        : layout.content.blocks.where((b) => b.id == piece.blockId).firstOrNull;
    final point = block == null
        ? layout.beginLocatorOf(slice)
        : layout.mapper.at(block, piece!.start);
    if (widget.session.currentAnchor?.samePosition(point) == true) return;
    _request = _pageRequest(page, anchor: point);
    _reader.reportVerticalPosition(page, point);
  }

  Future<void> _stripStep(bool forward) async {
    if (!isReady) return;
    await _reader.beginManualReading();
    if (!mounted || !isReady) return;
    final width = _stripBounds(_pair!).width;
    await scrollBy(forward ? width : -width);
  }

  Future<void> scrollBy(double delta, {bool automatic = false}) async {
    if (!mounted || _pair == null || delta == 0) return;
    if (_strip.loading) {
      if (!automatic) _strip.pending += delta;
      return;
    }
    if (!isReady) return;
    final pair = _pair!;
    final width = pair.strip.first.width;
    final position = _strip.value + delta;
    final limit = stripTravel(width, _size.width, hasNext: pair.right != null);
    if (position >= 0 &&
        (pair.right != null ? position < limit : position <= limit)) {
      _strip.value = position;
      // 只准备当前方向紧邻的一屏。抵达接缝才提交阅读位置。
      if (!automatic && delta.abs() > 1) {
        final distance = delta > 0 ? limit - position : position;
        if (distance <= _size.width && (delta < 0 || pair.right != null)) {
          _prepareAhead(
            delta > 0 ? PageTurnDirection.forward : PageTurnDirection.backward,
          );
        }
      }
      if (!(_strip.save?.isActive ?? false)) {
        _strip.save = Timer(const Duration(milliseconds: 230), _saveStrip);
      }
      return;
    }
    final forward = position >= 0;
    if (forward && pair.right == null) {
      _strip.value = limit;
      _saveStrip();
      if (!_reader.confirmsEnd(widget.session)) {
        if (!automatic) _reader.retryScan();
      } else if (automatic && !_waitingForPair) {
        ref.read(automaticReadingProvider(widget.bookId).notifier).finish('已到全书末尾');
      }
      return;
    }
    final revision = _strip.revision;
    final generation = _generation;
    bool valid() =>
        mounted &&
        generation == _generation &&
        revision == _strip.revision &&
        _pair == pair;
    _strip.loading = true;
    _SpreadPair? next;
    List<PreparedPage>? pages;
    try {
      final timer = StripTimings.begin();
      final ahead = await _takeAhead(forward);
      next = ahead?.pair;
      pages = ahead?.pages;
      if (!valid()) return;
      next ??= await _resolve(forward, from: pair);
      StripTimings.finish('adjacent', timer);
      if (!valid() || next == null) return;
      // 预备期间下载才完成的插图，按最新文件重新取图。
      if (pages != null &&
          pages.any((p) => p.hasFailedImages || !p.picturesCurrent(p.page))) {
        for (final page in pages) {
          page.dispose();
        }
        pages = null;
      }
      pages ??= await _load(next);
      if (!valid()) return;
      await _commitPreparedPair(pair.left, next.left);
      if (!valid()) return;
      final nextWidth = next.strip.first.width;
      final rest = position + (forward ? -width : nextWidth) + _strip.pending;
      _strip.pending = 0;
      // 换段和应用段内位移在同一帧完成，向回拖时避免闪到上一段的开头。
      final applied = rest.clamp(
        0.0,
        stripTravel(nextWidth, _size.width, hasNext: next.right != null),
      );
      _strip.value = applied;
      _presentPair(next, pages);
      next = null;
      pages = null;
      // 已提交的会话在下一帧才会交给 widget。此时才可继续处理快速拖动剩余的位移。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            revision != _strip.revision ||
            generation != _generation) {
          return;
        }
        _strip.loading = false;
        final pending = rest - applied + _strip.pending;
        _strip.pending = 0;
        if (pending != 0) {
          unawaited(scrollBy(pending, automatic: automatic));
        } else if (applied > 0) {
          _strip.save?.cancel();
          _strip.save = Timer(const Duration(milliseconds: 230), _saveStrip);
        }
      });
    } on LayoutCancelled {
      // 目录跳转、退出或重排已经接管。
    } catch (error, stack) {
      if (valid()) {
        AppErrors.report(error, stack, operation: '准备竖排相邻正文');
        if (automatic) {
          unawaited(
            ref.read(automaticReadingProvider(widget.bookId).notifier).pause(),
          );
        }
      }
    } finally {
      if (valid()) {
        _strip.loading = false;
        _strip.pending = 0;
      }
      next?.releaseLayouts();
      for (final page in pages ?? const <PreparedPage>[]) {
        page.dispose();
      }
    }
  }

  bool get _wideStrip => _size.width > _size.height;

  // 同章的所有切片共用一张纸。只重绘背景层，不让正文或图片重建。
  void _paintStripPaper(
    Canvas canvas,
    Size size,
    _SpreadPair pair,
    List<PreparedPage> pages,
  ) {
    final viewport = readingPaperBounds(
      size,
      edges: widget.settings.settings.bookEdges,
    );
    final parts = pair.strip;
    final origin = _strip.value;
    for (var i = 0; i < parts.length;) {
      final first = parts[i], index = i++;
      final id = first.page.layout.chapterId;
      while (i < parts.length && parts[i].page.layout.chapterId == id) {
        i++;
      }
      if (pages[index].page.cssBackground == null) continue;
      final tail = parts[i - 1];
      final start = first.offset - origin;
      final end = tail.offset + tail.width - origin;
      final area = Rect.fromLTRB(
        size.width - end,
        0,
        size.width - start,
        size.height,
      );
      if (!area.overlaps(viewport)) continue;
      final single =
          first.page.pageIndex == 0 &&
          i == index + 1 &&
          (i < parts.length ||
              first.page.layout.isComplete && first.page.layout.pageCount == 1);
      final extent = single ? first.width : math.max(first.art, size.width);
      final x = pinnedPaperStart(
        start - first.preceding,
        math.max(end, start - first.preceding + first.art),
        size.width,
        extent,
      );
      canvas.save();
      canvas.clipRect(area.intersect(viewport), doAntiAlias: false);
      pages[index].paintChapterPaper(
        canvas,
        Rect.fromLTWH(size.width - x - extent, 0, extent, size.height),
      );
      canvas.restore();
    }
  }

  Widget _buildStrip(double top, double bottom, ReaderState state) {
    final settings = widget.settings.settings;
    final margins = settings.pageMargins;
    final width = _wideStrip
        ? spreadTextWidth(_size.width, margins, settings.bookEdges)
        : math.max(
            1.0,
            _size.width -
                margins.left -
                margins.right -
                (settings.bookEdges ? 2 * bookEdgeWidth : 0),
          );
    final options = LayoutOptions(
      settings: settings,
      cssDark: widget.settings.theme.isNight,
      pageInk: (
        primary: widget.settings.theme.primary,
        secondary: widget.settings.theme.secondary,
      ),
      contentSize: Size(
        width,
        math.max(1, _size.height - top - bottom - margins.top - margins.bottom),
      ),
      paperInset: Offset(
        ((_wideStrip ? _size.width / 2 : _size.width) - width) / 2 +
            margins.horizontalOffset,
        top + margins.top,
      ),
      paperBottomInset: bottom + margins.bottom,
      textScaler: MediaQuery.textScalerOf(context),
      insertChapterTitle: widget.session.book.format == BookFormat.txt,
    );
    if (_viewport != options.layoutSignature) {
      _viewport = options.layoutSignature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _viewport == options.layoutSignature) {
          _reader.applyViewport(options);
        }
      });
    }
    final session = widget.session;
    final layout = session.layout;
    if (!session.scrolling &&
        layout != null &&
        layout.pageCount > 0 &&
        layout.options.layoutSignature == _viewport &&
        ref.read(annotationsProvider(widget.bookId)).hasValue) {
      _prepare((layout: layout, pageIndex: session.pageIndex));
    }
    final pair = _pair;
    if (pair == null) return const SizedBox.expand();
    final pages = _materials;
    final bounds = _stripBounds(pair);
    final surface = _surface(_size, pages);
    final leafWidth = pair.left.layout.contentSize.width;
    final dx = pair.left.layout.options.pageOrigin(_size).dx;
    // 固定版式漫画用整张纸，避免把伸入页眉页脚的画面裁在文字区域内。
    final full = pair.strip.any((p) => p.page.layout.content.isFixedImagePage);
    final clip = full
        ? readingPaperBounds(_size, edges: settings.bookEdges)
        : bounds;
    Rect cut(int side) {
      final part = pair.strip[side];
      if (part.page.layout.content.isFixedImagePage) {
        final end = dx + leafWidth + (_size.width - bounds.right);
        return Rect.fromLTRB(end - part.width, 0, end, _size.height);
      }
      return Rect.fromLTRB(
        dx + leafWidth - math.min(leafWidth, part.width),
        bounds.top,
        dx + leafWidth,
        bounds.bottom,
      );
    }

    _syncStripBars();
    final appearances = [
      for (final (i, part) in pair.strip.indexed)
        _canvas(part.page, i, current: true),
    ];
    // 无章底图时，纸面、书边和信息栏在同一段内都是静止的。
    // 过章和墨色切换仍会重建画笔，带底图的接缝仍逐帧跟随正文。
    final movingPaper = pages.any((p) => p.page.cssBackground != null);
    final body = Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _SpreadPainter((canvas, size) {
              surface.paintBase(canvas);
            }),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            painter: _SpreadPainter((canvas, size) {
              if (movingPaper) _paintStripPaper(canvas, size, pair, pages);
              if (settings.bookEdges) pages.first.paintEdges(canvas, surface);
              appearances.first.information!
                  .withColor(
                    pages.first.paperInformationColor(
                      widget.settings.theme.secondary,
                    ),
                  )
                  .paint(canvas, size);
            }, repaint: movingPaper ? _strip : null),
          ),
        ),
        Positioned.fromRect(
          rect: clip,
          child: ClipRect(
            child: Flow(
              clipBehavior: Clip.none,
              delegate: _StripTransform(_strip),
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final (side, page) in appearances.indexed)
                      Positioned(
                        key: ObjectKey(page.layout.page(page.pageIndex)),

                        left:
                            bounds.right -
                            clip.left -
                            leafWidth -
                            dx -
                            pair.strip[side].offset,
                        top: -clip.top,
                        width: _size.width,
                        height: _size.height,
                        child: ClipRect(
                          clipper: _StripClip(cut(side)),
                          child: RepaintBoundary(
                            child: pageWithRemotePictures(
                              CustomPaint(
                                painter: _StripContentPainter(
                                  pages[side],
                                  page,
                                  full || page.information!.bookmarked
                                      ? null
                                      : Offset(dx, bounds.top),
                                ),
                              ),
                              [page],
                              materials: [pages[side]],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (state.selection != null) ..._selectionLayers(pair, state),
        if (ref.watch(searchMenuAppearanceProvider(widget.bookId))
            case final menu?)
          IgnorePointer(
            child: CustomPaint(painter: _SpreadPainter(menu.paint)),
          ),
      ],
    );
    String? link(Offset p) {
      final hit = _hit(p);
      return hit == null ||
              !isReady ||
              state.selection != null ||
              state.controlsVisible
          ? null
          : readerLinkNearPoint(
              hit.$1.layout,
              hit.$1.pageIndex,
              p - _origin(hit.$1, hit.$2),
            )?.link;
    }

    return _ReaderCanvas(
      height: _size.height,
      child: _StripMotion(
        key: const ValueKey('vertical-scroll'),
        owner: this,
        child: ReaderLinkPress(
          bookId: widget.bookId,
          hit: link,
          child: readerUsesDesktopPanels
              ? ReaderLinkCursor(isLink: (p) => link(p) != null, child: body)
              : body,
        ),
      ),
    );
  }
}

/// 手指移动只更新绘制变换。Flow 同步更新命中坐标，无须逐帧重建整条正文。
class _StripTransform extends FlowDelegate {
  _StripTransform(this.offset) : super(repaint: offset);
  final _StripPosition offset;

  @override
  void paintChildren(FlowPaintingContext context) {
    context.paintChild(
      0,
      transform: Matrix4.translationValues(offset.value, 0, 0),
    );
  }

  @override
  bool shouldRepaint(_StripTransform oldDelegate) =>
      offset != oldDelegate.offset;
}

class _StripClip extends CustomClipper<Rect> {
  const _StripClip(this.bounds);
  final Rect bounds;
  @override
  Rect getClip(Size size) => bounds;
  @override
  bool shouldReclip(_StripClip oldClipper) => bounds != oldClipper.bounds;
}

/// 拖动、惯性、自动阅读都向右推进同一段文字。等待下一段时不累积自动阅读时间。
class _StripMotion extends StatefulWidget {
  const _StripMotion({super.key, required this.owner, required this.child});
  final _ReaderSpreadAreaState owner;
  final Widget child;
  @override
  State<_StripMotion> createState() => _StripMotionState();
}

class _StripMotionState extends State<_StripMotion>
    with SingleTickerProviderStateMixin
    implements StripDragTarget {
  late final AutomaticReadingNotifier _automatic;
  late final AutomaticScrollBackend _backend;
  late final Ticker _ticker;
  final _clock = FrameScrollDistance();
  FrictionSimulation? _fling;
  bool _moving = false;
  double _last = 0, _speed = 24;
  _ReaderSpreadAreaState get owner => widget.owner;

  @override
  void initState() {
    super.initState();
    owner._strip.motion = this;
    _automatic = owner.ref.read(
      automaticReadingProvider(owner.widget.bookId).notifier,
    );
    _ticker = createTicker(_tick);
    _backend = AutomaticScrollBackend(
      ready: () => owner.isReady && !owner._strip.loading,
      start: (speed) async {
        _stop();
        _speed = speed;
        _clock.reset();
        _ticker.start();
      },
      stop: () async {
        _stop();
        owner._saveStrip();
      },
      speed: (speed) => _speed = speed,
    );
    _automatic.attach(_backend);
  }

  // 只让远处的后台计页和全应用字体通知避开手势。相邻页仍正常准备。
  void _setMoving(bool value) {
    if (_moving == value) return;
    _moving = value;
    if (value) {
      LayoutWorkGate.hold(this);
    } else {
      LayoutWorkGate.release(this);
    }
    final binding = WidgetsBinding.instance;
    if (binding is ReadingFontBinding) binding.setReaderMoving(this, value);
  }

  void _stop() {
    _setMoving(false);
    _ticker.stop();
    _fling = null;
  }

  void _tick(Duration elapsed) {
    if (_fling case final motion?) {
      final t = elapsed.inMicroseconds / 1000000;
      final x = motion.x(t);
      unawaited(owner.scrollBy(x - _last));
      _last = x;
      if (motion.isDone(t) || motion.dx(t).abs() < 8) {
        _stop();
        owner._saveStrip();
      }
      return;
    }
    final distance = _clock.next(
      elapsed,
      _speed,
      waiting: !owner.isReady || owner._strip.loading || owner._atPendingTail,
    );
    _automatic.reportAdvancing(distance > 0);
    if (distance > 0) unawaited(owner.scrollBy(distance, automatic: true));
  }

  @override
  void startDrag(DragStartDetails details) {
    if (!mounted) return;
    _stop();
    _setMoving(true);
    unawaited(owner._reader.beginManualReading());
  }

  @override
  void updateDrag(DragUpdateDetails d) {
    if (mounted) unawaited(owner.scrollBy(d.delta.dx));
  }

  @override
  void cancelDrag() {
    if (!mounted) return;
    _setMoving(false);
    owner._saveStrip();
  }

  @override
  void endDrag(DragEndDetails d) {
    if (!mounted) return;
    final speed = d.velocity.pixelsPerSecond.dx;
    if (speed.abs() < 100) return cancelDrag();
    _last = 0;
    _fling = FrictionSimulation(.08, 0, speed.clamp(-3000, 3000));
    _ticker.start();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) {
      if (_fling != null) _stop();
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: startDrag,
      onHorizontalDragUpdate: updateDrag,
      onHorizontalDragCancel: cancelDrag,
      onHorizontalDragEnd: endDrag,
      onTapUp: (d) async {
        if (!await owner._tap(d.localPosition) && mounted) {
          _automatic.centerTap();
        }
      },
      onLongPressStart: (d) {
        owner._startingSelection = owner._select(d.localPosition);
      },
      onLongPressMoveUpdate: (d) {
        if (d.offsetFromOrigin.distance > kSelectionDragSlop) {
          unawaited(owner._select(d.localPosition, extend: true));
        }
      },
      child: widget.child,
    ),
  );
  @override
  void dispose() {
    if (identical(owner._strip.motion, this)) owner._strip.motion = null;
    _setMoving(false);
    _automatic.detach(_backend);
    _ticker.dispose();
    super.dispose();
  }
}
