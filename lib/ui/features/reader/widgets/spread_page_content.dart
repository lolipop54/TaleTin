part of '../views/reader_view.dart';

extension _SpreadPageContent on _ReaderSpreadAreaState {
  PaperSurface _surface(Size size, List<PreparedPage> pages) => PaperSurface(
    size, pages.first.page.theme, pages.first.backgroundImage,
    widget.settings.settings.bookEdges, spread: true, left: pages.first,
    right: pages.length > 1 ? pages.last : null,
  );

  Future<List<PreparedPage>> _load(_SpreadPair pair) async {
    final size = _size, cache = _barCache;
    final configuration = createLocalImageConfiguration(context);
    final pages = await Future.wait([
      PreparedPage.load(
        _canvas(pair.left, 0, current: false),
        configuration,
      ),
      if (pair.right != null)
        PreparedPage.load(
          _canvas(pair.right!, 1, current: false),
          configuration,
        ),
    ], cleanUp: (page) => page.dispose());
    try {
      if (mounted && cache != null) {
        final surface = _surface(size, pages);
        if (surface.colors(cache) == null) await surface.prepareColors(cache);
      }
      return pages;
    } catch (_) {
      for (final page in pages) { page.dispose(); }
      rethrow;
    }
  }
  double _artworkShift(SpreadPageRef page, int side) => spreadArtworkShift(
    Size(_size.width / 2, _size.height),
    side,
    edges: page.layout.options.settings.bookEdges,
    margins: page.layout.options.settings.pageMargins,
  );

  Offset _origin(SpreadPageRef page, int side) {
    final info = readerInformation(
      context,
      ref,
      widget.session,
      widget.settings.settings,
      widget.settings.theme,
      widget.session.chapterIndex,
      widget.session.chapterProgress,
    );
    return Offset(side * _size.width / 2, 0) +
        page.layout.options.pageOrigin(
          Size(_size.width / 2, _size.height),
          top: info.top,
          bottom: info.bottom,
          side: side,
        );
  }

  /// 同一个文字边界可能同时属于左页末和右页首。两页都可见时只保留
  /// 与高亮相接的一处；真正翻到不可见的相邻页时，仍可从该页继续扩选。
  ({int side, CaretGeometry caret})? _spreadCaret(
    _SpreadPair pair,
    Locator locator,
    bool atEnd,
  ) {
    final engine = ref.read(readerEngineProvider);
    final range = ref.read(readerProvider).selection;
    final reversed =
        range != null &&
        compareLocators(
              range.start,
              range.end,
              chapterOrdinals: chapterOrdinalsOf(widget.session.chapters),
            ) >
            0;
    final trailing = reversed ? !atEnd : atEnd;
    ({int side, CaretGeometry caret})? result;
    for (final (page, side) in [
      (pair.left, 0),
      if (pair.right != null) (pair.right!, 1),
    ]) {
      final caret = engine.caretAt(
        page.layout,
        page.pageIndex,
        locator,
        atEnd: trailing,
      );
      if (caret == null) continue;
      result = (side: side, caret: caret);
      if (trailing) break;
    }
    return result;
  }

  Rect _selectionBounds(_SpreadPair pair) {
    final last = pair.right ?? pair.left;
    return Rect.fromPoints(
      _origin(pair.left, 0),
      _origin(last, pair.right == null ? 0 : 1) +
          last.layout.contentSize.bottomRight(Offset.zero),
    );
  }

  List<({Annotation annotation, List<Rect> rects})> _marks(SpreadPageRef page) {
    final ordinals = chapterOrdinalsOf(widget.session.chapters);
    final engine = ref.read(readerEngineProvider);
    return [
      for (final a in ref.read(readerHighlightsProvider(widget.bookId)))
        if (!a.isBookmark && a.color != null)
          (
            annotation: a,
            rects: engine.selectionRects(
              page.layout,
              page.pageIndex,
              a.start,
              a.end ?? a.start,
              chapterOrdinals: ordinals,
            ),
          ),
    ];
  }

  PageCanvas _canvas(
    SpreadPageRef page,
    int side, {
    required bool current,
    _SpreadPair? spread,
  }) {
    final settings = widget.settings.settings;
    final state = ref.read(readerProvider);
    final engine = ref.read(readerEngineProvider);
    final selection = state.selection;
    late final pictures = ref.read(remotePictureLibraryProvider).book(widget.bookId, page.layout.contentVersion);
    final marks = _marks(page);
    final unit = ref.read(listeningViewStateProvider).value?.activeUnit;
    final infoSettings = settings;
    final pair = spread ?? (current ? _pair : _target);
    bool marked(SpreadPageRef p) =>
        ref
            .read(bookmarksProvider(widget.bookId))
            .value
            ?.any(
              (m) =>
                  m.locator.chapterId == p.layout.chapterId &&
                  p.layout.pageIndexOf(m.locator) == p.pageIndex,
            ) ??
        false;
    final images = ref.read(chapterContentRepositoryProvider);
    return PageCanvas(
      pdfScan: (path) => images.pdfScanLoader(
        widget.bookId, widget.session.book.contentVersion, path,
      ),
      layout: page.layout,
      pageIndex: page.pageIndex,
      theme: widget.settings.theme,
      textCache: _text,
      information: readerInformation(
        context,
        ref,
        widget.session,
        infoSettings,
        widget.settings.theme,
        widget.session.chapters.indexWhere(
          (c) => c.id == page.layout.chapterId,
        ),
        page.layout.progressOfPage(page.pageIndex),
        simplifiedPage: true,
        spreadSide: side,
        showReturnProgress: false,
        bookmarked:
            side == 1 &&
            (!current || !_pullingBookmark) &&
            (pair == null
                ? marked(page)
                : marked(pair.left) ||
                      (pair.right != null && marked(pair.right!))),
      ),
      selectionRects: selection == null || state.selectionFromMark
          ? const []
          : engine.selectionRects(
              page.layout,
              page.pageIndex,
              selection.start,
              selection.end,
              chapterOrdinals: chapterOrdinalsOf(widget.session.chapters),
            ),
      selectionHandles: [
        if (selection != null && !state.selectionFromMark)
          for (final end in [false, true])
            if (end != _draggedSelectionEnd)
              if (pair != null)
                if (_spreadCaret(
                      pair,
                      end ? selection.end : selection.start,
                      end,
                    )
                    case final position? when position.side == side)
                  position.caret,
      ],
      handleColor: context.gtColors.actionPrimary,
      highlights: [
        for (final m in marks)
          PageHighlight(
            color: pageHighlightColorOf(m.annotation.color),
            rects: m.rects,
          ),
      ],
      thoughtMarkers: [
        for (final m in marks)
          if (m.rects.isNotEmpty &&
              m.annotation.body.trim().isNotEmpty &&
              m.annotation.end != null &&
              engine.caretAt(
                    page.layout,
                    page.pageIndex,
                    m.annotation.end!,
                    atEnd: true,
                  ) !=
                  null)
            PageThoughtMarker(
              id: m.annotation.id,
              rect: thoughtMarkerRect(
                m.rects.last,
                page.layout.contentSize.width,
              ),
              color: widget.settings.theme.controlsColors.actionPrimary,
            ),
      ],
      speechRects: unit == null
          ? const []
          : speechRectsForPage(
              layout: page.layout,
              pageIndex: page.pageIndex,
              from: unit.sentenceStart,
              to: unit.sentenceEnd,
            ),
      pictures: () => pictures,
      resolveResource: (path) => ref
          .read(chapterContentRepositoryProvider)
          .resourceAbsolutePath(
            widget.bookId,
            widget.session.book.contentVersion,
            path,
          ),
    );
  }

  (SpreadPageRef, int)? _hit(Offset point) {
    final pair = _pair;
    if (pair == null) return null;
    final side = point.dx < _size.width / 2 ? 0 : 1;
    final page = side == 0 ? pair.left : pair.right;
    return page == null ? null : (page, side);
  }

  Future<bool> _select(Offset point, {bool extend = false}) async {
    final request = extend ? _selectionRequest : ++_selectionRequest;
    if (extend && await _startingSelection != true) return false;
    if (!mounted || request != _selectionRequest) return false;
    await ref.read(automaticReadingProvider(widget.bookId).notifier).discard();
    if (!mounted || !isReady || _moving || request != _selectionRequest) {
      return false;
    }
    final hit = _hit(point);
    if (hit == null) return false;
    final (page, side) = hit;
    final origin = _origin(page, side);
    final local = point - origin;
    final engine = ref.read(readerEngineProvider);
    final vm = ref.read(readerProvider.notifier);
    final state = ref.read(readerProvider);
    if (extend) {
      if (state.selection == null || state.selectionFromMark) return false;
      final locator = engine.locatorAtPoint(page.layout, page.pageIndex, local);
      if (locator != null) vm.extendSelection(locator);
    } else {
      final pair = _pair;
      if (!state.controlsVisible &&
          state.selection == null &&
          !ReaderDisplayTransition.isCovering(context) &&
          ref.read(imageViewingGestureProvider) == ImageViewingGesture.longPress) {
        final contents = ref.read(chapterContentRepositoryProvider);
        final session = widget.session;
        final opened = await openPagedReaderImage(
          context,
          ref,
          session: session,
          layout: page.layout,
          pageIndex: page.pageIndex,
          origin: origin,
          point: local,
          resolveResource: (path) => contents.resourceAbsolutePath(
            widget.bookId,
            session.book.contentVersion,
            path,
          ),
          theme: widget.settings.theme,
          tap: false,
          viewImages: true,
          artworkShift: _artworkShift(page, side),
        );
        if (opened || !mounted || request != _selectionRequest) return false;
      }
      final range = await engine.initialSelectionAtPoint(
        page.layout,
        page.pageIndex,
        local,
      );
      if (!mounted ||
          range == null ||
          request != _selectionRequest ||
          !isReady ||
          _moving ||
          _pair != pair ||
          ref.read(readerProvider).controlsVisible ||
          ref.read(readerProvider).selection != state.selection) {
        return false;
      }
      vm.startSelection(range.start, range.end);
    }
    return true;
  }

  Future<bool> _tap(Offset point) async {
    final auto = ref.read(automaticReadingProvider(widget.bookId).notifier);
    if (auto.consumePauseTap()) return true;
    final state = ref.read(readerProvider);
    if (state.controlsVisible) {
      ref.read(readerProvider.notifier).closePanel();
      return true;
    }
    if (state.selection != null) {
      ref.read(readerProvider.notifier).clearSelection();
      return true;
    }
    final hit = _hit(point);
    if (hit == null) return false;
    final (page, side) = hit;
    final origin = _origin(page, side);
    final local = point - origin;
    final canvas = _canvas(page, side, current: true);
    for (final marker in canvas.thoughtMarkers) {
      if (!marker.rect.inflate(8).contains(local)) continue;
      final note = ref
          .read(readerHighlightsProvider(widget.bookId))
          .firstWhere((a) => a.id == marker.id);
      if (!mounted) return true;
      final box = context.findRenderObject()! as RenderBox;
      await showThoughtPopover(
        context,
        body: note.body,
        theme: widget.settings.theme,
        anchor: marker.rect.shift(box.localToGlobal(origin)),
      );
      return true;
    }
    for (final mark in _marks(page)) {
      if (mark.annotation.id != searchPreviewId &&
          readerHighlightHit(mark.rects, local)) {
        ref
            .read(readerProvider.notifier)
            .startSelection(
              mark.annotation.start,
              mark.annotation.end ?? mark.annotation.start,
              fromMark: true,
            );
        return true;
      }
    }
    final artworkShift = _artworkShift(page, side);
    final footnote = readerPageHit(
      page.layout,
      page.pageIndex,
      local,
      artworkShift: artworkShift,
    );
    if (footnote != null && !footnote.image) {
      if (!mounted) return true;
      final box = context.findRenderObject()! as RenderBox;
      final shown = await openReaderLink(
        context,
        ref: ref,
        bookId: widget.bookId,
        chapters: widget.session.chapters,
        link: footnote.link!,
        footnote: footnote.footnote,
        numberedNote: footnote.numberedNote,
        readingOptions: page.layout.options,
        anchor: box.localToGlobal(origin + footnote.anchor),
        theme: widget.settings.theme,
      );
      if (!shown && mounted) {
        ref
            .read(readerProvider.notifier)
            .showNotice(footnote.footnote ? '没有找到脚注内容' : '书内链接读取失败，请重试');
      }
      return true;
    }
    if (!mounted) return true;
    return openPagedReaderImage(
      context,
      ref,
      session: widget.session,
      layout: page.layout,
      pageIndex: page.pageIndex,
      origin: origin,
      point: footnote?.image == true ? footnote!.anchor : local,
      resolveResource: canvas.resolveResource,
      theme: widget.settings.theme,
      tap: true,
      viewImages: ref.read(imageViewingGestureProvider) == ImageViewingGesture.tap,
      blockImages: page.layout.page(page.pageIndex)?.fragments,
      artworkShift: artworkShift,
    );
  }

  List<Widget> _selectionLayers(_SpreadPair pair, ReaderState state) {
    final engine = ref.read(readerEngineProvider);
    final rects = <Rect>[];
    final result = <Widget>[];
    for (final (page, side) in [
      (pair.left, 0),
      if (pair.right != null) (pair.right!, 1),
    ]) {
      final origin = _origin(page, side);
      rects.addAll(
        engine
            .selectionRects(
              page.layout,
              page.pageIndex,
              state.selection!.start,
              state.selection!.end,
              chapterOrdinals: chapterOrdinalsOf(widget.session.chapters),
            )
            .map((r) => r.shift(origin)),
      );
    }
    if (!state.selectionFromMark) {
      result.add(
        Positioned.fill(
          child: SelectionHandles(
            bookId: widget.bookId,
            state: state,
            layout: pair.left.layout,
            pageIndex: pair.left.pageIndex,
            origin: Offset.zero,
            theme: widget.settings.theme,
            paintIdleHandles: false,
            selectionSize: _size,
            selectionBounds: _selectionBounds(pair),
            onDragChanged: _selectionDragChanged,
            caretAt: (locator, atEnd) {
              final current = _pair!;
              final position = _spreadCaret(current, locator, atEnd);
              if (position == null) return null;
              final origin = _origin(
                position.side == 0 ? current.left : current.right!,
                position.side,
              );
              return CaretGeometry(
                left: position.caret.left + origin.dx,
                top: position.caret.top + origin.dy,
                height: position.caret.height,
              );
            },
            locatorAt: (point) {
              final hit = _hit(point);
              if (hit == null) return null;
              return engine.locatorAtPoint(
                hit.$1.layout,
                hit.$1.pageIndex,
                point - _origin(hit.$1, hit.$2),
              );
            },
            turnSelection: (forward) async {
              final before = _pair;
              await turn(forward);
              if (!mounted || _pair == before) return null;
              final edge = forward
                  ? _pair!.left
                  : (_pair!.right ?? _pair!.left);
              return engine.pageEdge(
                edge.layout,
                edge.pageIndex,
                atEnd: !forward,
              );
            },
          ),
        ),
      );
    }
    if (!_moving) {
      result.add(
        Positioned.fill(
          child: SelectionActions(
            bookId: widget.bookId,
            dictionaryTheme: widget.settings.theme,
            state: state,
            rects: rects,
            origin: Offset.zero,
            pageSize: _size,
          ),
        ),
      );
    }
    return result;
  }
}
