part of 'chapter_layout.dart';

/// 横竖排都只读当前分段的下一段。原文交给原来的字体准备入口，样式按原文对象和
/// 阅读环境复用。这里不创建分页器，也不改变当前分段、页码和进度。
extension _SectionPreparation on ChapterLayoutTask {
  void _prepareNearEnd() {
    final page = _shownPage;
    final next = _txtWindow + 1;
    if (page == null ||
        !_complete ||
        _pageCount - page > 4 ||
        _nextBody != null ||
        next >= _txtWindowCount ||
        (verticalSections
            ? _verticalWindows.containsKey(next)
            : _recentTxtWindows.containsKey(next))) {
      return;
    }
    _nextBody = _prepareBody(next, _preparationId);
  }

  Future<ChapterContent> _readSection(int window, LayoutToken? token) async {
    final pending = window == _txtWindow + 1 ? _nextBody : null;
    if (pending != null) {
      final ready = await pending;
      _checkActive(token);
      if (ready != null) return ready;
    }
    return _indexedSections!.readSection(window);
  }

  Future<ChapterContent?> _prepareBody(int window, int id) async {
    try {
      final body = await _indexedSections!.readSection(window);
      if (id != _preparationId) return null;
      // 和滚动共用样式缓存。后台只计算样式，不加载字体或创建文字画布。
      await CssLayoutStyles.resolveForScroll(
        body,
        options,
        sectionStyles: _sectionStyles,
      );
      return id == _preparationId ? body : null;
    } on Object {
      // 预读失败不影响已显示的页面。实际跨段时仍按原流程读取并报告错误。
      return null;
    }
  }
}

/// 切换正文分段。已有窗口保留原来的测量结果，未读分段按当前请求准备。
extension _SectionSelection on ChapterLayoutTask {
  Future<void> _selectTxtWindow(
    int window,
    LayoutToken? token, {
    bool fromStart = false,
  }) async {
    if (_windowReady && _txtWindow == window) return;
    if (verticalSections) {
      return _selectVerticalWindow(window, token, fromStart: fromStart);
    }
    final cached = _recentTxtWindows[window];
    final section = cached == null && _indexedSections != null
        ? await _readSection(window, token)
        : null;
    final sectionOptions = section == null
        ? null
        : await prepareSectionOptions?.call(section);
    _checkActive(token);
    if (_windowReady && _pages.isNotEmpty) {
      _recentTxtWindows[_txtWindow] = (
        source: _source,
        steps: _steps,
        pages: _pages,
        complete: _complete,
        snapshot: _snapshot,
      );
    }
    discardNextSection();
    _txtWindow = window;
    _windowReady = true;
    _recentTxtWindows.remove(window);
    while (_recentTxtWindows.length > 2) {
      final oldest = _recentTxtWindows.keys
          .where((i) => !_pinnedTxtWindows.containsKey(i))
          .firstOrNull;
      if (oldest == null) break;
      _recentTxtWindows.remove(oldest);
    }
    if (cached != null) {
      _source = cached.source;
      _steps = cached.steps;
      _pages = cached.pages;
      _complete = cached.complete;
      _snapshot = cached.snapshot;
    } else {
      _pages = [];
      _replaceWindow(
        _newSource(0, section, sectionOptions),
        null,
        cacheMore: false,
      );
    }
  }
}
