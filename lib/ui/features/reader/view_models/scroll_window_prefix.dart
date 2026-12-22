part of 'scroll_window.dart';

extension _ScrollWindowPrefix on ScrollWindow {
  bool _longChapter(ScrollEntry entry, double viewport) =>
      !entry.layout.content.isFixedImagePage &&
      entry.layout.height >= viewport * 6;

  // 脚注可能在章尾。复用已排好的列表时，同屏下一章的图片也要随正文一起交付。
  // 图片加载器按各章与目标视口的距离选图，远处的资源不会解码。
  Future<void> _prepareWindowResources(
    List<ScrollEntry> window,
    double offset,
    double viewport,
    int request,
  ) async {
    final prepare = prepareResources;
    if (prepare == null) return;
    for (final entry in window) {
      if (_disposed || request != _request) return;
      await prepare(entry.layout, offset, viewport);
      offset -= entry.layout.height;
    }
  }

  Future<List<ScrollEntry>> _around(
    ScrollEntry target,
    double local,
    LayoutOptions value,
    int request, {
    bool visibleOnly = false,
  }) async {
    final next = <ScrollEntry>[target];
    var above = local, below = target.layout.height - local;
    // 首屏优先时仍要补齐整个可见区域，不能显示空白或把目标行往上挪。
    final reserve = visibleOnly ? 0.0 : value.contentHeight * 2;
    final requiredBelow = visibleOnly ? value.contentHeight : reserve * 1.5;
    // A long current chapter can already cover many screens. Prepare adjacent
    // chapters only when the same distance reserve requires them; short chapters
    // still fill two screens above and three below before the window is shown.
    while (!next.first.atStart && above < reserve) {
      final entry = await _prepareNeighbor(
        next.first,
        value,
        request,
        forward: false,
      );
      next.insert(0, entry);
      above += entry.layout.height;
    }
    while (!next.last.atEnd(chapters.length) && below < requiredBelow) {
      final entry = await _prepareNeighbor(
        next.last,
        value,
        request,
        forward: true,
      );
      next.add(entry);
      below += entry.layout.height;
    }
    while (visibleOnly &&
        !next.first.atStart &&
        above + below < value.contentHeight) {
      final entry = await _prepareNeighbor(
        next.first,
        value,
        request,
        forward: false,
      );
      next.insert(0, entry);
      above += entry.layout.height;
    }
    return next;
  }

  /// 只在向后补章且已有两屏以上余量时等当前帧。到边、停稳或没有画面待画
  /// 都按原速排版。切后台时可能收不到帧回调，超时后仍检查取消信号。
  Future<void>? _waitForFrame(int request) {
    if (_disposed ||
        request != _request ||
        _opening ||
        isLanding ||
        entries.isEmpty ||
        !controller.hasClients) {
      return null;
    }
    final position = controller.position;
    if (!position.hasContentDimensions ||
        !position.isScrollingNotifier.value ||
        position.extentAfter <= 2 * position.viewportDimension) {
      return null;
    }
    final binding = WidgetsBinding.instance;
    if (!binding.framesEnabled || !binding.hasScheduledFrame) return null;
    return binding.endOfFrame.timeout(
      const Duration(milliseconds: 20),
      onTimeout: () {},
    );
  }

  Future<void> _appendPrefix(
    ScrollEntry entry,
    LayoutOptions value,
    int request,
  ) async {
    if (_disposed || request != _request || !controller.hasClients) {
      throw const ScrollPreparationCancelled();
    }
    final count = entries.length - (entries.last.key == entry.key ? 1 : 0);
    final before = entries.take(count);
    final top = before.fold<double>(0, (y, e) => y + e.layout.height);
    await prepareResources?.call(
      entry.layout,
      controller.offset - top,
      value.contentHeight,
    );
    if (_disposed || request != _request || !controller.hasClients) {
      throw const ScrollPreparationCancelled();
    }
    // 前面各格的身份、坐标及原文字位不动。只增加末端长度，不中断拖动或惯性。
    _replace([...before, entry], notify: true);
  }
}
