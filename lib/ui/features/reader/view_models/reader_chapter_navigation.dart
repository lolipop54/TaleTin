part of 'reader_session_view_model.dart';

extension _ReaderChapterNavigation on ReaderSessionNotifier {
  /// 跳到指定章节（目录跳转、上一章/下一章按钮）。
  Future<void> _goToChapter(int index) async {
    cancelProgressNavigation();
    await beginManualReading();
    _clearRestoredPosition();
    final session = _progressSession;
    if (session == null) return;
    if (index < 0 || index >= session.chapters.length) return;
    if (session.scrolling) {
      await requestScrollChapter(index);
      return;
    }
    if (index == session.chapterIndex) return;
    // 原书模式不做简化排版：切章 + 章首落点，正文由 WebView 画
    if (_mode.isOriginal) {
      await jumpToOriginalChapter(index, fraction: 0);
      return;
    }
    await _layoutChapter(
      chapterIndex: index,
      options: _options,
      anchor: null,
      targetFirst:
          session.book.format == BookFormat.txt &&
          _options?.settings.spreadEnabled == false,
    );
  }

  /// 按章节 ID 跳转（目录里的章节带的是 ID，不是序号）
  Future<void> _goToChapterId(String chapterId) async {
    final session = _progressSession;
    if (session == null) return;
    final index = session.chapters.indexWhere((c) => c.id == chapterId);
    if (index < 0) return;
    await goToChapter(index);
  }

  Future<void> _goToLocator(
    Locator locator, {
    bool restoringListening = false,
    bool manual = true,
  }) async {
    cancelProgressNavigation();
    final request = _progressRequest;
    traceBookmark('locator-request', {
      'target': bookmarkTraceLocator(locator),
      'from': bookmarkTraceLocator(_progressSession?.currentAnchor),
      'manual': manual,
      'restoringListening': restoringListening,
      'mode': _mode.name,
    });
    if (locator.needsRelocation ||
        !(_progressSession?.chapters.any((c) => c.id == locator.chapterId) ??
            false)) {
      final chapters = _progressSession?.chapters;
      if (chapters == null) return;
      final resolved = await _sessionRef
          .read(sourcePositionResolverProvider)
          .resolve(locator, chapters);
      if (!_sessionRef.mounted || request != _progressRequest) return;
      if (resolved == null) throw const ReaderFailure('原文已变化，无法准确定位，记录已保留');
      locator = resolved;
      traceBookmark('locator-resolved', {
        'target': bookmarkTraceLocator(locator),
      });
    }
    if (manual && !restoringListening) await beginManualReading();
    if (!restoringListening) _clearRestoredPosition();
    final session = _progressSession;
    if (session == null) return;
    final index = session.chapters.indexWhere((c) => c.id == locator.chapterId);
    if (index < 0) return;
    // 通用原书入口把Locator折成章内比例；书签走goToBookmark的精确DOM落点。
    if (session.scrolling) {
      requestScrollPosition(locator);
      return;
    }
    if (_mode.isOriginal) {
      final fraction = await _fractionOfLocatorIn(index, locator);
      if (fraction == null) return;
      await jumpToOriginalChapter(
        index,
        fraction: session.book.format == BookFormat.pdf
            ? (await _contentFor(session.chapters[index]))!.pdfPage!
                  .yOf(locator)
            : fraction,
        exact:
            session.book.format == BookFormat.pdf ||
                ReaderDeliveryExperiments.contentTarget
            ? locator
            : null,
      );
      return;
    }
    if (index == session.chapterIndex && session.layout != null) {
      final prepared = await session.layout!.ensureTarget(locator);
      if (!_sessionRef.mounted ||
          _progressSession?.layout?.identity != session.layout!.identity) {
        return;
      }
      final page = prepared.pageIndexOf(locator);
      if (page != null) {
        _publishLocation(
          _progressSession!.copyWith(
            layout: prepared,
            pageIndex: page,
            spreadTarget:
                session.book.format.isImageArchive ||
                    prepared.options.settings.spreadEnabled ||
                    prepared.rightToLeft
                ? locator
                : null,
          ),
        );
        if (manual && !restoringListening) await persist();
        return;
      }
    }
    await _layoutChapter(
      chapterIndex: index,
      options: _options,
      anchor: locator,
    );
  }
}
