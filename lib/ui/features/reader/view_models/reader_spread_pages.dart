part of 'reader_session_view_model.dart';

typedef SpreadPageRef = ({ChapterLayout layout, int pageIndex});

extension ReaderSpreadPages on ReaderSessionNotifier {
  /// 卷页已经画出的那一页就是落页。快速回翻时邻章预取可能仍在更换，
  /// 不能在松手或动画结束时再从邻章缓存里另取一份页面。
  Future<bool> commitManualPage(
    SpreadPageRef origin,
    SpreadPageRef target,
  ) async {
    cancelProgressNavigation();
    await beginManualReading();
    if (!_sessionRef.mounted) return false;
    final session = _scanSession;
    if (!origin.layout.samePageAs(
      session.layout,
      origin.pageIndex,
      session.pageIndex,
    )) {
      return false;
    }
    _clearRestoredPosition();
    if (origin.layout.chapterId == target.layout.chapterId) {
      _publishScan(
        session.copyWith(layout: target.layout, pageIndex: target.pageIndex),
      );
      unawaited(persist());
      return true;
    }
    final index = session.chapters.indexWhere(
      (chapter) => chapter.id == target.layout.chapterId,
    );
    return _layoutChapter(
      chapterIndex: index,
      options: target.layout.options,
      anchor: null,
      atChapterEnd: index < session.chapterIndex,
      preparedLayout: target.layout,
    );
  }

  /// 只查询、准备页面。双页可能跨章，但准备右页不能改动当前阅读位置。
  Future<SpreadPageRef?> adjacentSpreadPage(
    SpreadPageRef source,
    bool forward,
  ) async {
    final snapshot = _scanSession;
    final options = source.layout.options;
    final layout = source.layout;
    final adjacent = await layout.adjacentPage(
      source.pageIndex,
      forward: forward,
    );
    if (adjacent != null) {
      if (snapshot.book.format == BookFormat.pdf) {
        final chapter = snapshot.chapters.firstWhere(
          (c) => c.id == layout.chapterId,
        );
        await _sessionRef
            .read(chapterContentRepositoryProvider)
            .chapterForDisplay(bookId, chapter);
      }
      return adjacent;
    }
    final origin = snapshot.chapters.indexWhere(
      (c) => c.id == layout.chapterId,
    );
    if (origin < 0) return null;
    return _readableNeighbor(snapshot, origin, options, forward);
  }

  // 竖排横向滚动只记录右端可见的原文，不把横坐标写进旧的纵向滚动字段。
  void reportVerticalPosition(SpreadPageRef current, Locator point) {
    final session = _scanSession;
    if (!current.layout.samePageAs(session.layout, current.pageIndex, session.pageIndex) ||
        session.currentAnchor?.samePosition(point) == true) { return; }
    _clearRestoredPosition();
    _publishScan(session.copyWith(spreadTarget: point));
    confirmSimplifiedPage(current.layout, current.pageIndex);
  }

  Future<void> commitSpreadPage(
    SpreadPageRef origin,
    SpreadPageRef target, {
    bool continuous = false,
    ImageSide? imageSide,
  }) async {
    final session = _scanSession;
    // 同章的整章正文已经在会话中。分段排版仍以新页携带的那一段为准。
    final reuse = continuous &&
        session.book.format != BookFormat.pdf &&
        session.content?.chapterId == target.layout.chapterId;
    // 漫画一张图就是完整一章。翻页前已核对来源并读到图片，落页时
    // 直接接手同一份内容，避免第二次读压缩包以及等待上一页的进度写入。
    final picture = session.book.format.isImageArchive;
    final content =
        picture || target.layout.readsBySection || session.book.format == BookFormat.txt
        ? target.layout.content
        : reuse
        ? session.content!
        : await _sessionRef
              .read(chapterContentRepositoryProvider)
              .chapterForDisplay(
                bookId,
                session.chapters.firstWhere((c) => c.id == target.layout.chapterId),
              );
    await commitScanPage(
      current: origin.layout,
      currentPage: origin.pageIndex,
      next: target.layout,
      nextPage: target.pageIndex,
      content: content,
      saveOnPresentation: continuous || picture,
      imageSide: imageSide,
    );
  }
}

extension _ReadableNeighbor on _ReaderLayoutCoordinator {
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

  // 长章从原书生成索引可能占用正文任务，留给真正的翻页或跳转请求。
  bool _canPrefetchChapter(ReaderSession session, int index) =>
      switch (session.book.format) {
        BookFormat.txt =>
          session.chapters[index].textLength < kLongTxtChapterLength,
        BookFormat.epub || BookFormat.mobi || BookFormat.azw3 =>
          session.chapters[index].textLength < publicationSectionMinText,
        _ => true,
      };

  /// 沿书内顺序寻找真正排出页面的章节。纯图片章有页，空锚点章没有页。
  Future<SpreadPageRef?> _readableNeighbor(
    ReaderSession session,
    int origin,
    LayoutOptions options,
    bool forward,
  ) async {
    final step = forward ? 1 : -1;
    final version = _tokenVersion;
    for (
      var index = origin + step;
      index >= 0 && index < session.chapters.length;
      index += step
    ) {
      ChapterLayout? layout;
      if (session.book.format != BookFormat.pdf) {
        for (final cached in [
          session.layout,
          _nextChapterLayout,
          _previousChapterLayout,
        ]) {
          final ready = _matchingChapterLayout(cached, session, index, options);
          if (ready != null &&
              !ready.paginatesInWindows &&
              (ready.isComplete && ready.pageCount == 0 ||
                  (forward || ready.isComplete) &&
                      ready.page(forward ? 0 : ready.pageCount - 1) != null)) {
            layout = ready;
            break;
          }
        }
      }
      Future<ChapterLayout> prepare() =>
          _prepareNeighborChapter(session, index, options, atEnd: !forward);
      try {
        layout ??= await prepare();
      } on LayoutCancelled catch (error) {
        // 可见位置还在使用这轮排版时，补查一次刚被回收的邻章。
        if (_neighborToken?.isCancelled == true ||
            _tokenVersion != version ||
            error.reason != LayoutCancellationReason.cacheEvicted) {
          rethrow;
        }
        layout = await prepare();
      }
      if (_tokenVersion != version) {
        throw const LayoutCancelled(LayoutCancellationReason.requestSuperseded);
      }
      if (!layout.isEmpty) {
        return (
          layout: layout,
          pageIndex: forward ? layout.firstPage : layout.pageCount - 1,
        );
      }
    }
    return null;
  }
}
