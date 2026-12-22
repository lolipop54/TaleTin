import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'page_canvas.dart';
import 'prepared_page.dart';

/// 只保留当前阅读窗口的已解码图片。动画取得独立引用，落页或淘汰不会释放在途图片。
class PreparedPageCache {
  PreparedPageCache({this.budgetBytes = 48 * 1024 * 1024});

  final int budgetBytes;
  final _pages = <Object, PreparedPage>{};
  final _pending = <Object, Future<void>>{};
  Set<Object> _wanted = {};
  Object? _nextDrag;
  bool _disposed = false;
  PreparedFormulaImages? _formulas;
  Object? _formulaOwner;

  Object _key(PageCanvas page, ImageConfiguration configuration) => (
    page.layout.bookId,
    page.layout.contentVersion,
    page.layout.page(page.pageIndex),
    configuration,
    page.formulaColor,
  );

  int get bytes {
    final counted = <String, List<ui.Image>>{};
    return _pageBytes(counted) + (_formulas?.bytesOutside(counted) ?? 0);
  }

  int _pageBytes(Map<String, List<ui.Image>> counted) {
    return _pages.values.fold(
      0,
      (sum, page) => sum + page.countImageBytes(counted),
    );
  }

  /// 超预算而未保留材料时，仍按书页本身的图片声明决定是否预绘。
  bool hasBookImages(PageCanvas page, ImageConfiguration configuration) {
    final ready = _pages[_key(page, configuration)];
    return ready != null && ready.picturesCurrent(page)
        ? ready.hasBookImages
        : PreparedPage.needsImages(page);
  }

  void retain(List<PageCanvas> pages, ImageConfiguration configuration) {
    if (_disposed) return;
    _nextDrag = null;
    final current = pages.firstOrNull;
    final owner = current == null
        ? null
        : (
            current.layout.bookId,
            current.layout.contentVersion,
            current.layout.chapterId,
            current.theme.primary,
            configuration,
          );
    if (owner != _formulaOwner) {
      _formulas?.limitTo(0);
      _formulas = null;
      _formulaOwner = owner;
    }
    _wanted = {for (final page in pages) _key(page, configuration)};
    for (final key in _pages.keys.toList()) {
      if (!_wanted.contains(key)) _pages.remove(key)!.dispose();
    }
  }

  /// 静态页借出材料，由缓存复制引用；不再从磁盘重新解码当前页。
  void remember(PreparedPage page, ImageConfiguration configuration) {
    if (_disposed || page.hasFailedImages) return;
    final key = _key(page.page, configuration);
    if (!_wanted.contains(key) && key != _nextDrag) return;
    final previous = _pages[key];
    if (previous != null && previous.sameImagesAs(page)) return;
    _pages.remove(key)?.dispose();
    _pages[key] = page.clone();
    // 三个阅读页通常远小于预算；极端图文页按实际解码字节淘汰，不能无界保留。
    var available = budgetBytes - _pageBytes({});
    while (available < 0 && _pages.isNotEmpty) {
      _pages.remove(_pages.keys.first)!.dispose();
      available = budgetBytes - _pageBytes({});
    }
    _formulas?.limitTo(available);
  }

  bool contains(PageCanvas page, ImageConfiguration configuration) =>
      !_disposed &&
      (_pages[_key(page, configuration)]?.picturesCurrent(page) ?? false);

  PreparedPage? find(PageCanvas page, ImageConfiguration configuration) {
    final key = _key(page, configuration);
    final ready = _pages.remove(key);
    if (ready == null) return null;
    if (!ready.picturesCurrent(page)) {
      ready.dispose();
      return null;
    }
    _pages[key] = ready;
    // 内容相同，信息行、书签、选区和主题取本轮画面，避免沿用预取时的旧外观。
    return ready.cloneFor(page);
  }

  /// 在途动画还持有当前三页。额外只认下一次拖动的一页，仍计入原图片预算。
  /// 切换窗口后，未被新窗口接收的结果不能重新进入缓存。
  Future<void> prepareForDrag(
    PageCanvas page,
    ImageConfiguration configuration,
  ) {
    if (_disposed) return Future.value();
    final key = _key(page, configuration);
    final old = _nextDrag;
    if (old != null && old != key && !_wanted.contains(old)) {
      _pages.remove(old)?.dispose();
    }
    _nextDrag = key;
    return prepare(page, configuration);
  }

  Future<void> prepare(PageCanvas page, ImageConfiguration configuration) {
    final key = _key(page, configuration);
    if (_disposed || contains(page, configuration)) return Future.value();
    return _pending.putIfAbsent(key, () => _load(page, configuration, key));
  }

  Future<void> _load(
    PageCanvas page,
    ImageConfiguration configuration,
    Object key,
  ) async {
    try {
      if (_formulas == null &&
          _formulaOwner != null &&
          page.formulaColor != null) {
        _formulas = PreparedFormulaImages(budgetBytes - _pageBytes({}));
      }
      final prepared = await PreparedPage.load(
        page,
        configuration,
        formulas: _formulas,
      );
      try {
        remember(prepared, configuration);
      } finally {
        prepared.dispose();
      }
    } finally {
      _pending.remove(key);
    }
  }

  void dispose() {
    _disposed = true;
    _formulas?.limitTo(0);
    _formulas = null;
    _nextDrag = null;
    _wanted = {};
    for (final page in _pages.values) {
      page.dispose();
    }
    _pages.clear();
  }
}
