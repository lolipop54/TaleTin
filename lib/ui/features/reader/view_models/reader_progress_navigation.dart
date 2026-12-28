part of 'reader_session_view_model.dart';

/// 全书字数（进度分母；书表没写时用章节之和兜底）
int _bookTotalChars(ReaderSession session) {
  if (session.book.textLength > 0) return session.book.textLength;
  var total = 0;
  for (final chapter in session.chapters) {
    total += chapter.textLength;
  }
  return total;
}

/// 内容偏移 → 页序：用章内百分比换算，够准且与排版无关
int _pageForChapterOffset(ChapterLayout layout, Chapter chapter, int offset) {
  final length = chapter.estimatedLength
      ? chapter.textLength
      : layout.totalLength;
  if (length <= 0 || layout.pageCount == 0) return 0;
  final fraction = (offset / length).clamp(0.0, 1.0);
  final index = (fraction * layout.pageCount).floor();
  return index.clamp(0, layout.pageCount - 1);
}

/// 百分比先确定正文目标，再交给当前版式落页。
extension _ReaderProgressNavigation on ReaderSessionNotifier {
  /// 按百分比跳转（控制层进度滑块）。
  Future<void> _goToProgress(
    double fraction, {
    bool waitForOriginal = false,
  }) async {
    cancelProgressNavigation();
    final request = _progressRequest;
    await traceReaderWork('reader.progress.stop_automatic', beginManualReading);
    if (!_sessionRef.mounted || request != _progressRequest) return;
    // 进度分母尚为估计值时，只等到目标章节可用。用户继续翻页会撤回这次跳转。
    final input = _sessionRef
        .read(chapterContentRepositoryProvider)
        .session(bookId);
    if (input != null && !input.current.complete) {
      final stop = _preparingProgress = Completer<void>();
      try {
        while (input.current.phase == ContentPhase.preparing) {
          final snapshot = input.current;
          final catalog = snapshot.value!;
          final available = catalog.chapters
              .take(snapshot.stableCount)
              .fold<int>(0, (sum, c) => sum + c.textLength);
          if (fraction <= 0 || available >= fraction * catalog.textLength) {
            break;
          }
          await input.advance(snapshot.revision, cancelled: stop.future);
          if (!_sessionRef.mounted || request != _progressRequest) return;
        }
        if (input.current.error case final error?) throw error;
      } finally {
        if (identical(_preparingProgress, stop)) _preparingProgress = null;
      }
    }
    _clearRestoredPosition();
    final session = _progressSession;
    if (session == null || session.chapters.isEmpty) return;
    if (session.book.format.isImageArchive) {
      final pictures = session.pictures!;
      ({int page, double? y, ImageSide? side}) locate() => pictures.locate(
        fraction,
        scrolling: session.scrolling,
        spread: session.usesSimplifiedSpread,
      );
      var location = locate();
      final page = location.page;
      if (pictures.options.split != PictureSplit.off &&
          !session.usesSimplifiedSpread &&
          pictures.index.pendingOriginal.contains(page)) {
        // 同一原图的前、后半页共用一个页号；等到真实宽高再确定左右侧和图内位置。
        await _sessionRef
            .read(chapterContentRepositoryProvider)
            .chapterForDisplay(bookId, session.chapters[page]);
        if (!_sessionRef.mounted || request != _progressRequest) return;
        location = locate();
      }
      final point = Locator(
        bookId: bookId,
        contentVersion: session.book.contentVersion,
        chapterId: session.chapters[page].id,
        blockId: 'b0',
        utf16Offset: 0,
        imageY: location.y,
        imageSide: location.side,
      );
      if (session.scrolling) {
        requestScrollPosition(point);
        if (waitForOriginal) await waitForScrollPosition();
      } else {
        await goToLocator(point, manual: false);
      }
      return;
    }
    final target = (_bookTotalChars(session) * fraction.clamp(0.0, 1.0))
        .round();
    var consumed = 0;
    for (var i = 0; i < session.chapters.length; i++) {
      final length = session.chapters[i].textLength;
      if (consumed + length >= target || i == session.chapters.length - 1) {
        final within = (target - consumed).clamp(0, length).toInt();
        if (session.scrolling) {
          await traceReaderWork(
            'reader.progress.scroll_request',
            () => requestScrollChapter(
              i,
              fraction: length == 0 ? 0 : within / length,
            ),
          );
          if (waitForOriginal) {
            await traceReaderWork(
              'reader.progress.scroll_landing',
              waitForScrollPosition,
            );
            await traceReaderWork('reader.progress.persist', persist);
          }
          return;
        }
        if (_mode.isOriginal && ReaderDeliveryExperiments.contentTarget) {
          final chapterRequest = ++_originalChapterRequest;
          if (session.book.format.usesOriginalWebView &&
              ReaderDeliveryExperiments.originalPriority &&
              length >= 64 * 1024 &&
              i != session.chapterIndex) {
            _sessionRef
                .read(originalLayoutProvider(bookId))
                .value
                ?.prepareProgressChapter
                ?.call(i, length <= 0 ? 0 : within / length);
          }
          final content = await _contentFor(session.chapters[i]);
          if (!_sessionRef.mounted ||
              request != _progressRequest ||
              chapterRequest != _originalChapterRequest ||
              content == null) {
            if (request == _progressRequest) {
              cancelOriginalProgressPreparation?.call();
            }
            return;
          }
          final locator = locatorForFraction(
            content: content,
            bookId: bookId,
            contentVersion: session.book.contentVersion,
            chapterId: session.chapters[i].id,
            fraction: length <= 0 ? 0 : within / length,
          );
          if (locator == null) {
            cancelOriginalProgressPreparation?.call();
            return;
          }
          final previous = _contentProgressLanding;
          if (previous != null && !previous.done.isCompleted) {
            previous.done.complete();
          }
          final landing = (
            request: request,
            target: locator,
            done: Completer<void>(),
          );
          _contentProgressLanding = waitForOriginal ? landing : null;
          final moved = await jumpToOriginalChapter(
            i,
            fraction: length <= 0 ? 0 : within / length,
            exact: locator,
            preparedContent: content,
          );
          if (!moved || request != _progressRequest) return;
          if (waitForOriginal) {
            try {
              await traceReaderWork(
                'reader.progress.wait_content_landing',
                () => landing.done.future.timeout(const Duration(seconds: 10)),
              );
            } finally {
              if (identical(_contentProgressLanding, landing)) {
                _contentProgressLanding = null;
              }
            }
            if (request == _progressRequest) await persist();
          }
          return;
        }
        // 原书模式：按章内比例跳（进度滑块拖动会连续触发，这里只下发一次定位）
        if (_mode.isOriginal) {
          final fraction = length <= 0 ? 0.0 : within / length;
          if (readerWorkTraceEnabled) {
            ReaderWorkTrace.start('reader.progress.target', {
              'bookId': bookId,
              'fromChapter': session.chapterIndex,
              'targetChapter': i,
              'chapterTextLength': length,
              'chapterFraction': fraction,
              'waitForOriginal': waitForOriginal,
              'parallelEligible':
                  FirstSeekExperiments.parallelChapter &&
                  length >= 64 * 1024 &&
                  i != session.chapterIndex,
            })?.finish();
          }
          final previous = _progressLanding;
          if (previous != null && !previous.done.isCompleted) {
            previous.done.complete();
          }
          final landing = waitForOriginal
              ? (chapter: i, fraction: fraction, done: Completer<void>())
              : null;
          _progressLanding = landing;
          // 短章读取很快，提前挂载反而增加一轮帧调度；只并行读取较慢的大章。
          if (session.book.format.usesOriginalWebView &&
              FirstSeekExperiments.parallelChapter &&
              length >= 64 * 1024 &&
              i != session.chapterIndex) {
            _sessionRef
                .read(originalLayoutProvider(bookId))
                .value
                ?.prepareProgressChapter
                ?.call(i, fraction);
          }
          await traceReaderWork(
            'reader.progress.switch_chapter',
            () => jumpToOriginalChapter(i, fraction: fraction),
          );
          if (landing != null) {
            try {
              // 等真实落页确认；超时只报失败，不用固定延时掩盖闪回。
              await traceReaderWork(
                'reader.progress.wait_landing',
                () => landing.done.future.timeout(const Duration(seconds: 10)),
              );
            } finally {
              if (identical(_progressLanding, landing)) _progressLanding = null;
            }
            await traceReaderWork('reader.progress.persist', persist);
          }
          return;
        }
        if (!ReaderDeliveryExperiments.contentTarget &&
            i == session.chapterIndex &&
            session.layout != null &&
            !session.layout!.readsBySection) {
          // 章内按同口径换算到页
          final page = _pageForChapterOffset(
            session.layout!,
            session.chapters[i],
            within,
          );
          _publishScan(session.copyWith(pageIndex: page));
          return;
        }
        await _layoutChapter(
          chapterIndex: i,
          options: _options,
          anchor: null,
          chapterOffset: within,
          targetFirst: _options?.settings.spreadEnabled == false,
        );
        return;
      }
      consumed += length;
    }
  }
}
