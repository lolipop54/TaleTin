part of 'listening_controller.dart';

/// 从正在朗读的位置确定相邻逻辑章，准备好新的语音窗口后再交接。
extension _ListeningChapterNavigation on ListeningController {
  Future<void> _jump(int direction) async {
    await _readingHandoff;
    if (_book == null && snapshot.hasSession && !snapshot.followReading) {
      // 手动接管已关闭旧正文；以新的阅读落点准备目录，全程保持暂停。
      final epoch = _epoch + 1;
      await _start(
        snapshot.bookId,
        snapshot.resumeLocator!,
        playImmediately: false,
      );
      if (!_current(epoch) || snapshot.status != TtsStatus.paused) return;
    }
    final book = _book;
    if (book == null) return;
    final entries = book.chapters;
    final directory = source.directoryOf(book);
    final point = _unit?.startLocator ?? snapshot.resumeLocator;
    final actual = point == null ? null : directory?.chapterIdAt(point);
    final current = entries.indexWhere(
      (c) => c.id == (_targetChapter ?? actual ?? snapshot.logicalChapterId),
    );
    if (current < 0) return;
    final target = current + direction;
    if (target >= entries.length && directory?.scanningChapters == true) return;
    if (target < 0 || target >= entries.length) {
      _emit(snapshot.copyWith(error: direction < 0 ? '已经是第一章' : '已经是最后一章'));
      return;
    }
    // 必须先记录目标再 await，连续两次下一章才会走两章。
    final cancelledChapterTimer = _sleepChapter != null;
    if (cancelledChapterTimer) {
      _sleepChapter = null;
      _emit(
        snapshot.copyWith(
          sleepPolicy: const SleepPolicy.off(),
          remaining: null,
          notice: '手动换章，已取消读完本章定时',
        ),
      );
    }
    _targetChapter = entries[target].id;
    _targetDirection = direction;
    final epoch = _invalidate();
    _unit = null;
    _window.clear();
    _next = null;
    _emit(
      snapshot.copyWith(
        status: TtsStatus.preparing,
        sessionEpoch: epoch,
        confirmedLocator: null,
        activeUnit: null,
        error: null,
      ),
    );
    await _guard(epoch, () async {
      await _command(epoch, () async {
        await engine.stop();
        await positions?.flush();
      });
      if (_current(epoch)) await _loadTarget(epoch);
    });
  }

  Future<void> _loadTarget(int epoch) async {
    final book = _book!;
    Locator locator;
    SpeechWindow page;
    while (true) {
      final target = _targetChapter!;
      locator = await book.chapterStart(target);
      if (!_current(epoch)) return;
      page = await book.window(
        locator,
        sentenceStart: false,
        maxLength: _maxLength,
      );
      if (!_current(epoch)) return;
      while (page.units.isEmpty && page.next != null) {
        page = await book.window(
          page.next!,
          sentenceStart: false,
          maxLength: _maxLength,
        );
        if (!_current(epoch)) return;
      }
      final entries = book.chapters;
      final index = entries.indexWhere((c) => c.id == target);
      if (_targetDirection < 0 &&
          index > 0 &&
          (page.units.isEmpty || page.units.first.logicalChapterId != target)) {
        // 往前换章遇到图片/空范围，要继续向前找，不能又跳回原来的章。
        _targetChapter = entries[index - 1].id;
        continue;
      }
      break;
    }
    _targetChapter = null;
    _window.addAll(page.units);
    _next = page.next;
    _nextSentenceStart = false;
    // 新目标已准备好才通知阅读页；准备期间不再用上一章的确认位置跳回去。
    _emit(snapshot.copyWith(resumeLocator: locator, confirmedLocator: locator));
    await _advance(epoch);
  }
}
