part of 'reader_session_view_model.dart';

/// 听书只更新显示位置；与手动导航分开记录请求及取消原因。
mixin _ReaderSpeechFollow
    on
        AsyncNotifier<ReaderSession>,
        _ReaderLayoutCoordinator,
        _ReaderScrollPosition,
        _ReaderOriginalPosition {
  int _speechRequest = 0;
  @override
  ListeningFollowDiagnostics? _speechDiagnostics;
  void cancelSpeechFollow() {
    _speechRequest++;
    _speechDiagnostics?.step('sessionCancel', {'request': _speechRequest});
  }

  // 朗读进入已经上屏的右页时只移动高亮。此时调整字号或窗口，应按正在
  // 读的字重新配对；右侧也可能属于下一章，章节和字位需要一起取。
  @override
  (int, Locator)? _spreadSpeechTarget(
    ReaderSession session,
    LayoutOptions options,
  ) {
    if (_mode.isOriginal || session.scrolling) return null;
    if (!options.settings.spreadEnabled &&
        session.layout?.options.settings.spreadEnabled != true) {
      return null;
    }
    final speech = ref.read(listeningServiceProvider).snapshot;
    final target = speech.bookId == bookId ? speech.pageFollowLocator : null;
    if (target == null ||
        target.contentVersion != session.book.contentVersion) {
      return null;
    }
    final index = session.chapters.indexWhere((c) => c.id == target.chapterId);
    return index < 0 ? null : (index, target);
  }

  /// 跟随只替换显示状态；不保存页首、不启动翻页动画。同页直接返回。
  Future<void> followSpeech(
    Locator locator, {
    ListeningFollowDiagnostics? diagnostics,
  }) async {
    _speechDiagnostics = diagnostics;
    final request = ++_speechRequest;
    final session = state.value;
    final options = _options;
    void log(String event, [Map<String, Object?> details = const {}]) =>
        diagnostics?.step(event, {
          'request': request,
          'currentRequest': _speechRequest,
          'mounted': ref.mounted,
          ...details,
        });
    log('sessionBegin', {
      'hasSession': session != null,
      'hasOptions': options != null,
      'mode': _mode.name,
      'scrolling': session?.scrolling,
    });
    if (session == null) {
      log('sessionSkip', {'reason': 'noSession'});
      return;
    }
    var index = session.chapters.indexWhere((c) => c.id == locator.chapterId);
    if (index < 0) {
      // 正式章表可能先于朗读队列到达。只在旧章号消失时按原句换算位置。
      final input = ref.read(chapterContentRepositoryProvider).session(bookId);
      if (input != null) {
        final mapped = await input.resolve(locator);
        if (!ref.mounted ||
            request != _speechRequest ||
            !identical(state.value?.chapters, session.chapters)) {
          return;
        }
        if (mapped != null) {
          locator = mapped;
          index = session.chapters.indexWhere((c) => c.id == locator.chapterId);
        }
      }
    }
    if (index < 0) {
      log('sessionSkip', {'reason': 'unknownChapter'});
      return;
    }
    if (session.scrolling) {
      requestScrollPosition(locator, animated: true);
      log('scrollRequested', {'token': speechScrollToken});
      return;
    }
    if (_mode.isOriginal) {
      if (session.chapterIndex == index) {
        log('sessionSkip', {'reason': 'sameOriginalChapter'});
        return;
      }
      log('contentBegin', {'targetChapter': index});
      final content = await ref
          .read(chapterContentRepositoryProvider)
          .chapter(bookId, session.chapters[index]);
      if (!ref.mounted || request != _speechRequest || !_mode.isOriginal) {
        log('sessionDiscard', {'stage': 'originalContent'});
        return;
      }
      _invalidateLayoutRequests();
      _originalExact = locator;
      _pendingOriginalFraction = 0;
      state = AsyncData(
        session.copyWith(
          chapterIndex: index,
          content: content,
          pageIndex: 0,
          clearOriginalPosition: true,
        ),
      );
      log('chapterPublished', {'chapter': index});
      return;
    }
    if (options == null) {
      log('sessionSkip', {'reason': 'noOptions'});
      return;
    }
    var layout = session.layout;
    var content = session.content;
    if (layout == null || layout.chapterId != locator.chapterId) {
      log('contentBegin', {'targetChapter': index});
      final indexed = await _layoutIndexedChapter(
        ref,
        bookId,
        session,
        index,
        options,
        target: locator,
      );
      if (request != _speechRequest || !ref.mounted) return;
      if (indexed != null) {
        layout = indexed;
        content = null;
      } else {
        content = await ref
            .read(chapterContentRepositoryProvider)
            .chapter(bookId, session.chapters[index]);
        if (request != _speechRequest || !ref.mounted) {
          log('sessionDiscard', {'stage': 'content'});
          return;
        }
        log('layoutBegin');
        layout = await ref
            .read(readerEngineProvider)
            .layoutWindow(
              LayoutRequest(
                book: session.book,
                bookId: bookId,
                contentVersion: session.book.contentVersion,
                chapter: session.chapters[index],
                content: content,
                options: options,
              ),
              target: locator,
            );
      }
    }
    if (!ref.mounted ||
        request != _speechRequest ||
        _mode.isOriginal ||
        options != _options) {
      log('sessionDiscard', {
        'stage': 'layout',
        'sameOptions': options == _options,
      });
      return;
    }
    log('ensureTargetBegin');
    layout = await layout.ensureTarget(locator);
    if (!ref.mounted ||
        request != _speechRequest ||
        _mode.isOriginal ||
        options != _options) {
      log('sessionDiscard', {'stage': 'ensureTarget'});
      return;
    }
    final page = layout.pageIndexOf(locator);
    final strip =
        page != null &&
        layout.rightToLeft &&
        ref
                .read(readerSettingsProvider(bookId))
                .value
                ?.settings
                .pageTurnEffect ==
            PageTurnEffect.scroll;
    if (!identical(state.value?.chapters, session.chapters)) return;
    if (page == null ||
        (!strip && layout == session.layout && page == session.pageIndex)) {
      log('sessionSkip', {
        'reason': page == null ? 'pageMissing' : 'samePage',
        'page': page,
      });
      return;
    }
    final changedChapter = session.chapterIndex != index;
    if (changedChapter) _invalidateLayoutRequests();
    state = AsyncData(
      ReaderSession(
        book: session.book,
        chapters: session.chapters,
        chapterIndex: index,
        content: layout.readsBySection ? null : content,
        layout: layout,
        pageIndex: page,
        spreadTarget: options.settings.spreadEnabled || strip ? locator : null,
        viewportSignature: options.layoutSignature,
      ),
    );
    _watchLayout(layout);
    if (changedChapter) {
      _prefetchNext(index, options);
      _prefetchPrevious(index, options);
    }
    log('pagePublished', {'chapter': index, 'page': page});
  }
}
