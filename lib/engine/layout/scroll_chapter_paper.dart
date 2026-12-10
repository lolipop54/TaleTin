part of 'scroll_chapter.dart';

extension on ScrollChapter {
  double _paperExtent(
    LayoutOptions options,
    ChapterLayout? paged,
    double? artHeight, {
    required bool bookEnd,
  }) {
    final paper = options.scrollPaperHeight ?? options.contentHeight;
    final outsideText = paper - options.contentHeight;
    // 章首是纸的顶边，下一章首字在接缝以下一个页眉的位置。
    // 同理，本章的最后一行及页脚都必须落在本章纸面内。
    var extent = math.max(height + outsideText, artHeight ?? paper);
    final last = paged?.pages.lastOrNull;
    if (last != null && artHeight == null) {
      final start = paged!.beginLocatorOf(last);
      // 表格续页可能先画表框或重复表头，取末页与滚动正文共有的第一行。
      for (final fragment in last.fragments) {
        if (fragment.frameOnly ||
            fragment.block.isDecoration ||
            fragment.block.isPageImage ||
            fragment.block.positionedOverlay) {
          continue;
        }
        final anchor = start.copyWith(
          blockId: fragment.block.blockId,
          utf16Offset: fragment.sourceStart,
        );
        final local = paintedOffsetOf(anchor);
        if (local == null) continue;
        final onPage =
            fragment.y +
            (fragment.block.isText
                ? fragment.block.textTopOf(fragment.lineFrom)
                : 0);
        extent = math.max(extent, local - onPage + paper);
        break;
      }
    }
    // 全书末尾由正文视口限制最大滑动距离，页眉页脚已经留在屏幕上。
    return bookEnd ? math.max(height, extent - outsideText) : extent;
  }
}
