part of '../chapter_layout.dart';

/// 分段中的页还可能继续填字。这里只索引已经封口的页，并限制在调用方看到的快照内。
class _VerticalIndex {
  // 首屏提前交付时，记下原本请求排到的页号。同一段重新定位会换掉索引。
  int? requestedThrough;
  final _byBlock = <String, List<int>>{};
  int _indexed = 0;

  int? find(ChapterLayout layout, Locator target, int fromPage) {
    final pages = layout.pages;
    while (_indexed < pages.length) {
      final index = _indexed++;
      String? previous;
      for (final piece in pages[index].vertical!.pieces) {
        if (previous == piece.blockId) continue;
        previous = piece.blockId;
        final hits = _byBlock[previous] ??= <int>[];
        if (hits.isEmpty || hits.last != index) hits.add(index);
      }
    }
    int? endPage;
    for (final index in _byBlock[target.blockId] ?? const <int>[]) {
      if (index < fromPage) continue;
      if (index >= pages.length) break;
      for (final piece in pages[index].vertical!.pieces) {
        if (piece.blockId != target.blockId) continue;
        if (target.utf16Offset >= piece.start &&
            target.utf16Offset < piece.end) {
          return index;
        }
        if (target.utf16Offset == piece.end) endPage = index;
      }
    }
    // 同段在两页之间的偏移属于下一页，不能在后页还没排到时提前交付前页。
    if (!layout.isComplete &&
        endPage == pages.length - 1 &&
        target.utf16Offset !=
            layout._contentBlockOf(target.blockId)?.runLength) {
      return null;
    }
    return endPage;
  }
}

extension _VerticalTask on ChapterLayoutTask {
  // 保留最近两段的断点和原文索引。新段字体和分页器就绪后再交接。
  Future<void> _selectVerticalWindow(
    int window,
    LayoutToken? token, {
    required bool fromStart,
  }) async {
    final saved = _verticalWindows[window];
    VerticalPaginator next;
    if (saved == null) {
      final section = await _readSection(window, token);
      final active = await prepareSectionOptions?.call(section) ?? options;
      _checkActive(token);
      next = await VerticalPaginator.open(
        section,
        active,
        measurements: verticalMeasurements,
        sectionStyles: _sectionStyles,
        previousSection: _vertical,
        fromStart: fromStart,
        title: window == 0 ? chapter.title : '',
      );
      try {
        _checkActive(token);
      } catch (_) {
        next.close();
        rethrow;
      }
      next.firstPage = _windowOffset(window);
    } else {
      next = saved.pager;
      _verticalWindows.remove(window);
    }
    if (_vertical case final current?) {
      // 回到缓存段或更换字体时未交接的旧主字体也要及时释放。
      if (current.complete) current.close();
      _verticalWindows[_txtWindow] = (pager: current, index: _verticalIndex);
    }
    while (_verticalWindows.length > 2) {
      final oldest = _verticalWindows.keys
          .where((i) => !_pinnedTxtWindows.containsKey(i))
          .firstOrNull;
      if (oldest == null) break;
      final expired = _verticalWindows.remove(oldest)!.pager;
      expired.restart?.save(force: true);
      expired.close();
    }
    discardNextSection();
    _txtWindow = window;
    _windowReady = true;
    _vertical = next;
    _verticalIndex = saved?.index ?? _VerticalIndex();
    _pages = next.pages;
    _snapshot = null;
    _complete = next.complete;
    _failure = null;
  }

  ChapterLayout _verticalView(bool copy) {
    final p = _vertical!;
    return ChapterLayout._(
      bookId: bookId,
      contentVersion: contentVersion,
      chapterId: chapter.id,
      chapterTitle: chapter.title,
      blocks: p.frozenBlocks,
      pages: copy ? List.unmodifiable(_pages) : _pages,
      mapper: _mapper,
      totalLength: _totalLength,
      content: content,
      options: p.composer.options,
      firstPage: _firstPage,
      consumedBeforeWindow: _txtOffset,
      txtWindow: verticalSections ? _txtWindow : null,
      task: this,
      blockOrders: p.composer.tree.blockIndexById,
      isComplete: _complete,
    ).._verticalIndex = _verticalIndex;
  }

  Future<void> _verticalStep() async {
    _checkActive();
    if (_failure != null) throw _failure!;
    final p = _vertical!;
    final count = _pages.length;
    try {
      await p.step(
        keepSectionFont: verticalSections && _txtWindow + 1 < _txtWindowCount,
      );
    } catch (error) {
      _failure = error;
      p.close();
      rethrow;
    }
    _checkActive();
    if (_pages.length != count || p.complete) {
      p.restart?.save(force: p.complete);
    }
    if (p.complete) {
      _complete = true;
      if (verticalSections) {
        _prepareNearEnd();
        _windowPageCounts[_txtWindow] = _pageCount - _txtOffset;
      }
      onExactPages?.call((
        chapter: chapter.ordinal,
        window: verticalSections ? _txtWindow : -1,
        offset: _txtOffset,
        windows: verticalSections ? _txtWindowCount : 1,
        pages: _pageCount - _txtOffset,
      ));
    }
    if (_complete || count != _pages.length) _snapshot = null;
  }

  Future<void> _prepareRestart(
    Locator? target,
    int? page,
    bool end, {
    bool reset = false,
    bool disk = true,
  }) async {
    final old = _vertical!;
    final store = verticalStore;
    if (store == null || old.composer.content.textLength < 512) return;
    if (!reset && old.started) return;
    final o = old.composer.options;
    final title = _txtWindow == 0 ? chapter.title : '';
    final content = old.composer.content;
    final key =
        old.restart?.key ??
        await store.identity(
          bookId: bookId,
          title: title,
          content: content,
          layout: [
            'verticalRestart1',
            contentVersion,
            chapter.id,
            chapter.contentPath,
            _txtWindow,
            _txtOffset,
            EnglishHyphenation.fingerprint,
            o.chapterSignature,
            o.contentSize.width,
            o.contentSize.height,
            for (var i = 1; i <= o.settings.fontSize + 8; i++)
              o.textScaler.scale(i.toDouble()),
          ].join('|'),
          fontFamily: o.settings.fontFamily,
        );
    if (key == null) return;
    final restart = VerticalRestart(store, bookId, key, _txtOffset);
    if (reset) {
      final pager = await old.restartForPosition(
        restart,
        title: title,
        target: target,
        page: page,
        end: end,
        disk: disk,
      );
      _vertical = pager;
      _verticalIndex = _VerticalIndex();
      _pages = pager.pages;
      _complete = false;
      _failure = null;
    } else {
      old.firstPage = _txtOffset;
      old.restart = restart;
      if (disk) await restart.seek(old, target, page, end);
    }
    _snapshot = null;
  }

  Future<ChapterLayout> _ensureVertical(
    Locator? target,
    int? page,
    bool atEnd,
    LayoutToken? token,
    int lookAhead,
    int budget,
  ) async {
    final earlier =
        _firstPage > _txtOffset &&
        !atEnd &&
        (target == null
            ? (page ?? _txtOffset) < _firstPage
            : _pages.isEmpty || _verticalView(false).precedesWindow(target));
    await _prepareRestart(target, page, atEnd, reset: earlier);
    _checkActive(token);
    try {
      final result = await _readVertical(
        target,
        page,
        atEnd,
        token,
        lookAhead,
        budget,
      );
      if (_firstPage == _txtOffset ||
          target == null ||
          result.pageIndexOf(target) != null) {
        return result;
      }
    } on InvalidVerticalRestart {
      // 原文位置未落在完整字形的边界，回退到本节开头。
    }
    await _prepareRestart(null, null, false, reset: true, disk: false);
    return _readVertical(target, page, atEnd, token, lookAhead, budget);
  }

  Future<ChapterLayout> _readVertical(
    Locator? target,
    int? page,
    bool atEnd,
    LayoutToken? token,
    int lookAhead,
    int budget,
  ) async {
    final watch = Stopwatch()..start();
    var searched = 0;
    int? found;
    while (!_complete) {
      _checkActive(token);
      if (!atEnd) {
        if (target != null && found == null && _pages.length > searched) {
          found = _verticalView(false)._pageIndexOf(target, fromPage: searched);
          searched = _pages.length;
        }
        final wanted = target == null ? page ?? _firstPage : found;
        if (wanted != null &&
            _pageCount > wanted &&
            (_pageCount > wanted + lookAhead || _vertical!.preparingFormulas)) {
          if (page == null &&
              target == null &&
              _pages.length == 1 &&
              lookAhead > 0 &&
              (_vertical!.composer.content.tables.isNotEmpty ||
                  _vertical!.composer.tree.flows.isNotEmpty)) {
            _verticalIndex.requestedThrough = wanted + lookAhead;
          }
          break;
        }
      }
      await _verticalStep();
      if (watch.elapsedMicroseconds >= budget) {
        await Future<void>.delayed(Duration.zero);
        watch.reset();
      }
    }
    _checkActive(token);
    _vertical?.restart?.save(force: true);
    return snapshot;
  }
}

/// 竖排向前跨段时，续排因后文公式尚未就绪而中断的几页。
extension VerticalSectionContinuation on ChapterLayout {
  bool _sameStart(ChapterLayoutTask owner, int index) =>
      _verticalIndex?.requestedThrough != null &&
      index == firstPage &&
      !isComplete &&
      !owner.isDisposed &&
      identical(_verticalIndex, owner._verticalIndex) &&
      identical(page(index), owner._pages.firstOrNull);

  /// 落页时仍拿着首屏的快照。只接受从这一页继续排出的结果。
  ChapterLayout? continuedSection(int index) {
    final owner = task;
    if (owner == null ||
        !_sameStart(owner, index) ||
        owner._pageCount <= index + 1) {
      return null;
    }
    return owner.snapshot;
  }

  /// 下一拖已开始。等待公式时不占用分页器，反向翻页、跳转和退出都能接管。
  Future<ChapterLayout?> continueSectionForDrag(
    int index, {
    required bool Function() stillDragging,
  }) async {
    final owner = task;
    final through = _verticalIndex?.requestedThrough;
    if (owner == null || through == null) return null;
    bool active() =>
        owner._foreground == 0 &&
        owner._failure == null &&
        _sameStart(owner, index) &&
        stillDragging();
    if (!active()) return null;
    try {
      final pager = owner._vertical!;
      if (pager.preparingFormulas) {
        await pager.composer.measurer.prepareMath(pager.composer.content);
        if (!active()) return null;
      }
      return await owner._serial(() async {
        while (active() && !owner._complete && owner._pageCount <= through) {
          await owner._verticalStep();
          if (!owner._complete && owner._pageCount <= through) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        return active() ? continuedSection(index) : null;
      });
    } on Object {
      // 预备失败不影响在播的动画。分页错误由 _verticalStep 保存，正式取页时照常处理。
      return null;
    }
  }
}

extension _VerticalWindowOrigin on ChapterLayout {
  bool? _beforeVerticalRestart(Locator locator) {
    if (pages.first.vertical != null && firstPage > consumedBeforeWindow) {
      final first = pages.first.start;
      if (locator.blockId == first.blockId) {
        return locator.utf16Offset < first.utf16Offset;
      }
      if (_orderOf(locator.blockId) >= 0) {
        return _orderOf(locator.blockId) < _orderOf(first.blockId);
      }
    }
    return null;
  }
}

extension _VerticalPageText on ChapterLayout {
  // 页内可能有多个表格单元格或跨页的同一段。重复表头、列表标号和装饰
  // 不在 pieces 中。按原文区间合并相邻字形，长段只截取本页一次。
  String _verticalTextOf(PageSlice page) {
    final text = StringBuffer();
    var id = '', start = 0, end = 0;
    void append() {
      if (end <= start) return;
      final i = _orderOf(id);
      if (i < 0) return;
      final b = blocks[i];
      if (b.isDecoration || b.text.isEmpty) return;
      text.write(
        b.text.substring(
          start.clamp(0, b.text.length),
          end.clamp(0, b.text.length),
        ),
      );
    }

    for (final piece in page.vertical!.pieces) {
      if (piece.end <= piece.start) continue;
      if (id != piece.blockId || end != piece.start) {
        append();
        id = piece.blockId;
        start = piece.start;
      }
      end = piece.end;
    }
    append();
    return text.toString();
  }
}
