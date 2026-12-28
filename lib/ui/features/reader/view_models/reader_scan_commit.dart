part of 'reader_session_view_model.dart';

extension ReaderScanCommit on ReaderSessionNotifier {
  /// 重复句的页首由真实 DOM 点确定，不能搜索相同摘录后落到第一次出现的位置。
  Future<void> commitOriginalScanPosition(
    Locator locator,
    double fraction,
  ) async {
    _originalReportExact = locator;
    _exactOriginalFraction = fraction;
    _publishScan(
      _scanSession.copyWith(
        originalAnchor: locator,
        originalFraction: fraction,
      ),
    );
    await persist();
  }

  /// 只提交已经准备好的相邻页，不重新排版，也不走会暂停自动任务的手动入口。
  Future<void> commitScanPage({
    required ChapterLayout current,
    required int currentPage,
    required ChapterLayout next,
    required int nextPage,
    required ChapterContent content,
    bool saveOnPresentation = false,
    ImageSide? imageSide,
  }) async {
    final session = _scanSession;
    if (!current.samePageAs(session.layout, currentPage) ||
        session.pageIndex != currentPage) {
      throw StateError('扫描期间阅读位置已改变');
    }
    final chapter = session.chapter.id == next.chapterId
        ? session.chapterIndex
        : session.chapters.indexWhere((c) => c.id == next.chapterId);
    if (chapter < 0) return;
    _clearRestoredPosition();
    if (chapter != session.chapterIndex) {
      if (session.book.format == BookFormat.txt &&
          !_matchesTextChapter(next, session.chapters[chapter])) {
        // 读者翻页期间恰好补全了临时尾章。保持动画目标的原文位置，用新正文落页。
        await _layoutChapter(
          chapterIndex: chapter,
          options: next.options,
          anchor: next.beginLocatorOf(next.page(nextPage)),
          targetFirst: true,
        );
        return;
      }
      _invalidateLayoutRequests();
      _previousChapterLayout = current;
    }
    _publishScan(
      session.copyWith(
        chapterIndex: chapter,
        content: content,
        layout: next,
        pageIndex: nextPage,
        spreadTarget: imageSide == null
            ? null
            : next
                  .beginLocatorOf(next.page(nextPage))
                  .copyWith(imageSide: imageSide),
      ),
    );
    // 竖排连滚在新纸面画完后由 confirmSimplifiedPage 保存。此刻 persist
    // 只能写入上一张已确认的纸面，等待这次重复写入会卡住手指下的内容。
    if (!saveOnPresentation || _visualPresenters.isEmpty) await persist();
    if (chapter != session.chapterIndex && _options != null) {
      _prefetchNext(chapter, _options!);
    }
  }
}
