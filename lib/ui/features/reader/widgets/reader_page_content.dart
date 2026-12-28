part of '../views/reader_view.dart';

// 正文、图片与翻页材料的组装；状态与视口提交仍留在 PageArea。
extension _ReaderPageContent on _PageAreaState {
  Widget _page(ReaderSession session, ReadingSettings settings, Size pageSize) {
    final layout = session.layout;
    if (layout == null || !session.isReady) {
      // 首屏：参数已提交，等排版结果；此处保持稳定加载态，不先闪空页
      return const _PreparingState();
    }
    final resolve = ref.read(chapterContentRepositoryProvider);
    final bookId = widget.bookId;
    final version = session.book.contentVersion;
    late final pictures = ref
        .read(remotePictureLibraryProvider)
        .book(bookId, version);
    final pullingBookmark = BookmarkPullScope.activeOf(context);

    // 书页包括顶部信息、正文及底部状态，静态页与翻页共用完整画布。
    // 正文仍按扣除信息区后的尺寸排版，选区坐标也使用相同原点。
    // 选区（原型）：只画在本章内，跨章选区不验证
    final selection = widget.state.selection;
    // 持久高亮（笔记与高亮记录）：铺在文字下面，随分页重算（S6）。
    // 第一次还没读出来时先不画这一页：等高亮到位再一起显示，
    // 不然会先看到一段没有底色的正文、隔一下底色才补上
    final annotationsAsync = ref.watch(annotationsProvider(bookId));
    final annotations = ref.watch(readerHighlightsProvider(bookId));
    if (!annotationsAsync.hasValue && annotationsAsync.isLoading) {
      return const _PreparingState();
    }
    final speech = ref.watch(listeningViewStateProvider).value;
    final unit = speech?.hasSession == true ? speech?.activeUnit : null;
    List<Rect> rectsFor(ChapterLayout source, int index) {
      // 点已有高亮选出来的选区不铺临时底色：那一段本来就有高亮底色，再叠一层
      // 看起来就像高亮被画了两遍、颜色变重（真机反馈）
      if (selection == null || widget.state.selectionFromMark) return const [];
      // 跨章选区：按章节顺序裁到这一章（首章到章末、末章从章首、中间章整章）
      return ref
          .read(readerEngineProvider)
          .selectionRects(
            source,
            index,
            selection.start,
            selection.end,
            chapterOrdinals: chapterOrdinalsOf(session.chapters),
          );
    }

    // 这一页上每条标注的矩形（只算本章里的记录，跨章选区由引擎裁到本章）
    List<({Annotation annotation, List<Rect> rects})> marksFor(
      ChapterLayout source,
      int index,
    ) {
      if (annotations.isEmpty) return const [];
      final ordinals = chapterOrdinalsOf(session.chapters);
      final engine = ref.read(readerEngineProvider);
      final result = <({Annotation annotation, List<Rect> rects})>[];
      for (final annotation in annotations) {
        if (annotation.isBookmark || annotation.color == null) continue;
        final end = annotation.end ?? annotation.start;
        final first = ordinals[annotation.start.chapterId],
            last = ordinals[end.chapterId];
        final current = ordinals[source.chapterId];
        if (first == null ||
            last == null ||
            current == null ||
            current < first ||
            current > last) {
          continue;
        }
        final rects = engine.selectionRects(
          source,
          index,
          annotation.start,
          end,
          chapterOrdinals: ordinals,
        );
        if (rects.isEmpty) continue;
        result.add((annotation: annotation, rects: rects));
      }
      return result;
    }

    List<CaretGeometry> handlesFor(ChapterLayout source, int index) {
      if (selection == null || widget.state.selectionFromMark) return const [];
      final engine = ref.read(readerEngineProvider);
      return [
        for (final end in [false, true])
          if (end != _draggedSelectionEnd)
            ?engine.caretAt(
              source,
              index,
              end ? selection.end : selection.start,
              atEnd: end,
            ),
      ];
    }

    List<PageThoughtMarker> thoughtsFor(ChapterLayout source, int index) => [
      for (final mark in marksFor(source, index))
        if (mark.annotation.body.trim().isNotEmpty &&
            ref
                    .read(readerEngineProvider)
                    .caretAt(
                      source,
                      index,
                      mark.annotation.end!,
                      atEnd: true,
                    ) !=
                null)
          PageThoughtMarker(
            id: mark.annotation.id,
            rect: thoughtMarkerRect(mark.rects.last, source.contentSize.width),
            color: widget.settings.theme.controlsColors.actionPrimary,
          ),
    ];

    final barCache = PaperBarScope.of(context);
    PageCanvas content(ChapterLayout source, int index) => PageCanvas(
      pdfScan: (path) => resolve.pdfScanLoader(bookId, version, path),
      barCache: barCache,
      barViewport: pageSize,
      onPrepared: source.samePageAs(layout, index, session.pageIndex)
          ? (prepared) {
              _currentMaterial?.dispose();
              _currentMaterial = prepared.clone();
            }
          : null,
      onReady: source.samePageAs(layout, index, session.pageIndex)
          ? () {
              _pagePrepared(source, index);
              if (!ReaderDeliveryExperiments.incremental) {
                return;
              }
              final reader = ref.read(readerSessionProvider(bookId).notifier);
              final next = reader.peekNext(), previous = reader.peekPrevious();
              _prepareWindow(source, index, [
                if (next != null) content(next.layout, next.pageIndex),
                if (previous != null)
                  content(previous.layout, previous.pageIndex),
              ], current: content(source, index));
            }
          : null,
      textCache: _textCache,
      paperSize: MediaQuery.sizeOf(context),
      information: readerInformation(
        context,
        ref,
        session,
        settings,
        widget.settings.theme,
        session.chapters.indexWhere((c) => c.id == source.chapterId),
        source.progressOfPage(index),
        simplifiedPage: true,
        bookmarked:
            !pullingBookmark &&
            (ref
                    .watch(bookmarksProvider(bookId))
                    .value
                    ?.any(
                      (mark) =>
                          mark.locator.chapterId == source.chapterId &&
                          source.pageIndexOf(mark.locator) == index,
                    ) ??
                false),
        showReturnProgress:
            source.chapterId == session.chapter.id &&
            index == session.pageIndex,
      ),
      layout: source,
      pageIndex: index,
      theme: widget.settings.theme,
      selectionRects: rectsFor(source, index),
      selectionHandles: handlesFor(source, index),
      handleColor: context.gtColors.actionPrimary,
      thoughtMarkers: thoughtsFor(source, index),
      highlights: [
        for (final mark in marksFor(source, index))
          PageHighlight(
            color: pageHighlightColorOf(mark.annotation.color),
            rects: mark.rects,
          ),
      ],
      speechRects: unit == null
          ? const []
          : speechRectsForPage(
              layout: source,
              pageIndex: index,
              from: unit.sentenceStart,
              to: unit.sentenceEnd,
            ),
      pictures: () => pictures,
      resolveResource: (path) =>
          resolve.resourceAbsolutePath(bookId, version, path),
    );
    Widget page(ChapterLayout source, int index) => content(source, index);
    final peekNext = ref
        .read(readerSessionProvider(bookId).notifier)
        .peekNext();
    final peekPrevious = ref
        .read(readerSessionProvider(bookId).notifier)
        .peekPrevious();

    // 同一轮resolve和动画共用目标任务。已解码的邻页直接使用，避免PDF命中后
    // 仍重新排队检查文件；尚未准备好时继续走仓库补图与失败恢复。
    final adjacentTasks = <bool, Future<SpreadPageRef?>>{};
    Future<SpreadPageRef?> adjacent(bool forward) =>
        adjacentTasks.putIfAbsent(forward, () async {
          final target = forward ? peekNext : peekPrevious;
          if (target != null &&
              _pageMaterials.contains(
                content(target.layout, target.pageIndex),
                createLocalImageConfiguration(context),
              )) {
            return target;
          }
          try {
            return await ref
                .read(readerSessionProvider(bookId).notifier)
                .prepareAdjacentForTurn(forward);
          } catch (_) {
            // 找邻页失败时不会进入 prepareFold，下一次手势需要重新请求。
            adjacentTasks.remove(forward);
            rethrow;
          }
        });

    final currentCanvas = content(layout, session.pageIndex);
    Offset originFor(Size size) => layout.options.pageOrigin(
      size,
      top: currentCanvas.information?.top ?? 0,
      bottom: currentCanvas.information?.bottom ?? 0,
    );
    final manual = PageTurnArea(
      orderDragSamples: true,
      deferBookFontRefresh: true,
      key: _inputKey,
      inputRevision: (settings, pageSize, session.book.contentVersion),
      effect: settings.pageTurnEffect,
      animationDurationMs: ref.watch(pageTurnDurationProvider),
      leftTapNextPage: ref.watch(leftTapNextPageProvider),
      reverseReading: layout.rightToLeft,
      fastTurnAllowed: () =>
          ref.read(readerProvider).allowsRapidPageTurns &&
          !ReaderDisplayTransition.isCovering(context),
      onManualStart: () => unawaited(
        ref.read(automaticReadingProvider(bookId).notifier).discard(),
      ),
      onTapIntercept: (point) async {
        final auto = ref.read(automaticReadingProvider(bookId).notifier);
        if (auto.consumePauseTap()) return true;
        final ratio = point.dx / pageSize.width;
        if (auto.canResume &&
            ratio >= GtReadingTapZones.previousEdge &&
            ratio <= GtReadingTapZones.nextEdge) {
          auto.centerTap();
          return true;
        }
        await auto.discard();
        if (!mounted) return true;
        final canvas = currentCanvas;
        final origin = originFor(context.size!);
        final localPoint = point - origin;
        for (final marker in canvas.thoughtMarkers) {
          if (!marker.rect.inflate(8).contains(localPoint)) continue;
          final note = annotations.firstWhere((a) => a.id == marker.id);
          await ref
              .read(readerSessionProvider(bookId).notifier)
              .beginManualReading();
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
        // 点到已有的高亮/笔记：直接开它的操作菜单（改颜色、编辑想法、删除），
        // 不再翻页（S6）；矩形已经是页内容盒坐标，减掉原点即可命中。
        // fromMark：只摆菜单，不画手柄与临时底色
        for (final mark in marksFor(layout, session.pageIndex)) {
          if (mark.annotation.id == searchPreviewId) continue;
          final local = point - origin;
          if (readerHighlightHit(mark.rects, local)) {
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
        // 脚注标记：先弹脚注内容，不直接跳页；气泡右下角再提供“跳转”。
        // 按矩形命中（脚注标记很小，按字符反查容易点偏）。
        final link = readerPageHit(layout, session.pageIndex, localPoint);
        if (link != null && !link.image) {
          if (!mounted) return true;
          final box = context.findRenderObject()! as RenderBox;
          final shown = await openReaderLink(
            context,
            ref: ref,
            bookId: bookId,
            chapters: session.chapters,
            link: link.link!,
            footnote: link.footnote,
            numberedNote: link.numberedNote,
            readingOptions: layout.options,
            anchor: box.localToGlobal(origin + link.anchor),
            theme: widget.settings.theme,
          );
          if (!shown && mounted) {
            ref
                .read(readerProvider.notifier)
                .showNotice(link.footnote ? '没有找到脚注内容' : '书内链接读取失败，请重试');
          }
          return true;
        }
        if (!mounted) return true;
        final table = layout.page(session.pageIndex)?.vertical?.tableView;
        if (table != null && table.preview.contains(localPoint)) {
          await showVerticalTable(context, canvas, table, _currentMaterial);
          return true;
        }
        return openPagedReaderImage(
          context,
          ref,
          session: session,
          layout: layout,
          pageIndex: session.pageIndex,
          origin: origin,
          point: link?.image == true ? link!.anchor : localPoint,
          resolveResource: canvas.resolveResource,
          theme: widget.settings.theme,
          tap: true,
          viewImages:
              ref.read(imageViewingGestureProvider) == ImageViewingGesture.tap,
        );
      },
      resolvePage: (direction) async {
        final target = await adjacent(direction == PageTurnDirection.forward);
        if (!mounted || target == null) {
          adjacentTasks.remove(direction == PageTurnDirection.forward);
          return null;
        }
        return page(target.layout, target.pageIndex);
      },
      onNextDrag: session.book.format == BookFormat.pdf
          ? null
          : (landing, direction, isPending) {
              final source = landing.page.layout;
              final step = direction == PageTurnDirection.forward ? 1 : -1;
              final at = landing.page.pageIndex + step;
              if (!mounted ||
                  source.samePageAs(layout, at, session.pageIndex)) {
                return;
              }
              if (identical(source.identity, layout.identity) &&
                  source.page(at) != null) {
                unawaited(_prepareNextDrag(content(source, at)));
                return;
              }
              if (step > 0 &&
                  source.rightToLeft &&
                  source.paginatesInWindows &&
                  !settings.spreadEnabled &&
                  identical(source.identity, layout.identity) &&
                  source.firstPage == landing.page.pageIndex) {
                bool current() =>
                    mounted &&
                    isPending() &&
                    widget.bookId == bookId &&
                    widget.settings.settings == settings &&
                    layout.samePageAs(
                      widget.session.layout,
                      session.pageIndex,
                      widget.session.pageIndex,
                    );
                unawaited(() async {
                  final next = await source.continueSectionForDrag(
                    landing.page.pageIndex,
                    stillDragging: current,
                  );
                  if (next != null &&
                      current() &&
                      next.task?.isDisposed != true) {
                    await _prepareNextDrag(content(next, at));
                  }
                }());
                return;
              }
              final next = ref
                  .read(readerSessionProvider(bookId).notifier)
                  .peekAfterLanding(
                    source,
                    landing.page.pageIndex,
                    forward: step > 0,
                  );
              if (next != null) {
                unawaited(
                  _prepareNextDrag(content(next.layout, next.pageIndex)),
                );
              }
            },
      prepareFold: (direction) {
        final forward = direction == PageTurnDirection.forward;
        final target = forward ? peekNext : peekPrevious;
        if ((settings.pageTurnEffect == PageTurnEffect.curl ||
                settings.pageTurnEffect == PageTurnEffect.inkWash) &&
            target != null) {
          final configuration = createLocalImageConfiguration(context);
          final to = _pageMaterials.find(
            content(target.layout, target.pageIndex),
            configuration,
          );
          if (to != null) {
            final from = _pageMaterials.find(currentCanvas, configuration);
            if (from != null) {
              adjacentTasks.remove(forward);
              from.prepareText();
              to.prepareText();
              return FoldFrames(from, to, _rasterCache);
            }
            to.dispose();
          }
        }
        return adjacent(forward)
            .then<FoldFrames?>((target) {
              if (!mounted || target == null) return null;
              return FoldFrames.load(
                content(layout, session.pageIndex),
                content(target.layout, target.pageIndex),
                createLocalImageConfiguration(context),
                rasterCache: _rasterCache,
                materialCache: _pageMaterials,
              );
            })
            .whenComplete(() {
              adjacentTasks.remove(forward);
            });
      },
      // 翻页动画期间暂停菜单与手柄触摸，手柄外观已在书页画布中。
      traceLabel: 'simplified',
      onSettling: (direction) {
        _rasterBackward = direction == PageTurnDirection.backward;
        _setPageTurning(true);
      },
      onGestureFinished: () {
        _setPageTurning(false);
      },
      turnId: '${layout.chapterId}#${session.pageIndex}',
      currentPage: currentCanvas,
      nextPage: peekNext == null
          ? null
          : page(peekNext.layout, peekNext.pageIndex),
      previousPage: peekPrevious == null
          ? null
          : page(peekPrevious.layout, peekPrevious.pageIndex),
      // 有选区时点正文中间先取消选区，不切控制栏（原型交互）
      onCenterTap: () {
        final vm = ref.read(readerProvider.notifier);
        if (widget.state.selection != null) {
          vm.clearSelection();
          return;
        }
        ref.read(automaticReadingProvider(bookId).notifier).centerTap();
      },
      onPreparedTurn: (from, to) => ref
          .read(readerSessionProvider(bookId).notifier)
          .commitManualPage(
            (layout: from.page.layout, pageIndex: from.page.pageIndex),
            (layout: to.page.layout, pageIndex: to.page.pageIndex),
          ),
      onTurn: (direction) async {
        final notifier = ref.read(readerSessionProvider(bookId).notifier);
        final result = direction == PageTurnDirection.forward
            ? await notifier.nextPage()
            : await notifier.previousPage();
        if (!mounted) return false;
        switch (result) {
          case PageTurnResult.moved:
            return true;
          case PageTurnResult.interrupted:
            return false;
          case PageTurnResult.atBookStart:
            _showNotice('已经是第一页了');
            return false;
          case PageTurnResult.atBookEnd:
            _showNotice('已经是最后一页了');
            return false;
        }
      },
    );
    final size = pageSize;
    return AutomaticScanArea(
      bookId: bookId,
      catalog: session.chapters,
      canFinish: () =>
          ref.read(readerSessionProvider(bookId).notifier).confirmsEnd(session),
      page: (
        bookId: bookId,
        contentVersion: version,
        layout: (
          layout.options.layoutSignature,
          widget.settings.theme,
          annotations,
        ),
        page: (layout.chapterId, session.pageIndex),
      ),
      ready: () =>
          mounted &&
          widget.session.isReady &&
          !_pageTurning &&
          layout.samePageAs(
            ref.read(readerSessionProvider(bookId)).value?.layout,
            session.pageIndex,
          ) &&
          LayoutOptions(
                cssDark: widget.settings.theme.isNight,
                settings: ref
                    .read(readerSettingsProvider(bookId))
                    .requireValue
                    .settings,
                contentSize: layout.contentSize,
                paperInset: layout.options.paperInset,
                paperRightInset: layout.options.paperRightInset,
                paperBottomInset: layout.options.paperBottomInset,
                textScaler: layout.options.textScaler,
                // 与当前排版用同一个「是否补章题」开关，签名才有可比性。
                insertChapterTitle: layout.options.insertChapterTitle,
              ).layoutSignature ==
              layout.options.layoutSignature,
      vertical: layout.rightToLeft,
      bounds: Offset.zero & size,
      paper: widget.settings.theme.background,
      line: widget.settings.theme.secondary,
      child: ReaderLinkPress(
        bookId: bookId,
        hit: (point) =>
            _pageTurning || selection != null || widget.state.controlsVisible
            ? null
            : readerLinkNearPoint(
                layout,
                session.pageIndex,
                point - originFor(pageSize),
              )?.link,
        child: readerUsesDesktopPanels
            ? ReaderLinkCursor(
                isLink: (point) {
                  if (_pageTurning ||
                      selection != null ||
                      widget.state.controlsVisible) {
                    return false;
                  }
                  final local = point - originFor(pageSize);
                  return currentCanvas.thoughtMarkers.any(
                        (marker) => marker.rect.inflate(8).contains(local),
                      ) ||
                      readerPageLinkAt(layout, session.pageIndex, local);
                },
                child: manual,
              )
            : manual,
      ),
      prepare: (_) async {
        final notifier = ref.read(readerSessionProvider(bookId).notifier);
        final target = await notifier.prepareAdjacent(true);
        if (!mounted) throw StateError('阅读页已关闭');
        final targetContent = target == null
            ? null
            : session.book.format == BookFormat.txt
            ? target.layout.content
            : await resolve.chapter(
                bookId,
                session.chapters.firstWhere(
                  (c) => c.id == target.layout.chapterId,
                ),
              );
        if (!mounted) throw StateError('阅读页已关闭');
        final frames = await ScanFrames.load(
          content(layout, session.pageIndex),
          target == null ? null : content(target.layout, target.pageIndex),
          createLocalImageConfiguration(context),
          size,
          MediaQuery.devicePixelRatioOf(context),
        );
        return ScanPreparation(
          frames,
          target == null
              ? null
              : () => notifier.commitScanPage(
                  current: layout,
                  currentPage: session.pageIndex,
                  next: target.layout,
                  nextPage: target.pageIndex,
                  content: targetContent!,
                ),
          footerTarget: target,
          targetPage: target == null
              ? null
              : (target.layout.chapterId, target.pageIndex),
        );
      },
    );
  }
}
