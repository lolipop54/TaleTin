part of 'chapter_layout.dart';

/// 独立引擎只消费阅读器同一个分页迭代器。页首确定就能计数，
/// 不保留整章页列表、翻页图片和前台断点。
Future<List<int>> countChapterPages({
  required LayoutRequestForCount input,
  bool vertical = false,
  VerticalCountFont? countFont,
  void Function(PageSlice page)? onPage,
  void Function(int pages)? onCount,
  int? Function(int window, int offset, int windows)? knownPages,
  void Function(ExactPageCount)? onExactWindow,
  void Function(int pages)? onWindowComplete,
  required Future<void> Function() yieldToControls,
  Future<LayoutOptions> Function(ChapterContent)? prepareSectionOptions,
}) async {
  final batch = Stopwatch()..start();
  await EnglishHyphenation.prepare();
  var count = 0;
  void sealed() {
    count++;
    onCount?.call(1);
  }

  final task = ChapterLayoutTask(
    bookId: input.bookId,
    contentVersion: input.version,
    chapter: input.chapter,
    content: input.content,
    indexedSections: input.sections,
    verticalSections: vertical && input.sections != null,
    vertical: vertical && input.content != null
        ? await VerticalPaginator.open(
            input.content!,
            input.options,
            title: input.chapter.title,
            countFont: countFont,
          )
        : null,
    prepareSectionOptions: prepareSectionOptions,
    options: input.options,
    onPageSealed: onPage == null ? sealed : null,
  );
  try {
    final counts = <int>[];
    for (
      var window = 0;
      window == 0 || window < task._txtWindowCount;
      window++
    ) {
      final windows = task._txtWindowCount == 0 ? 1 : task._txtWindowCount;
      final offset = task._windowOffset(window);
      int? known() => knownPages?.call(window, offset, windows);
      var exact = known();
      count = 0;
      if (exact == null) {
        if (task._txtWindowCount > 0) await task._selectTxtWindow(window, null);
        // 连续装饰、空表和长表完成测量后都可能迅速生成多页。即使计时尚未到期，
        // 也每八页处理一次暂停、取消和前台已算完的结果。
        final longTable = task.content.tables.any((t) => t.cells.length >= 32);
        var checkedAt = 0;
        bool shouldYield() =>
            batch.elapsedMilliseconds >= 6 || count - checkedAt >= 8;
        if (vertical) {
          final pager = task._vertical!
            ..onPageSealed = onPage == null ? sealed : null;
          while (!task._complete) {
            await task._verticalStep();
            // 独立计页器不回翻。每次只保留新封口的一批，交付后用绝对页号继续。
            if (onPage != null && pager.pages.isNotEmpty) {
              for (final page in pager.pages) {
                sealed();
                onPage(page);
              }
              pager.firstPage += pager.pages.length;
              pager.pages.clear();
            }
            if (shouldYield()) {
              checkedAt = count;
              await yieldToControls();
              batch.reset();
              exact = known();
              if (exact != null) break;
            }
          }
        } else {
          await task._source.measurer.prepareMath(task.content);
          final steps = !longTable
              ? task._steps
              : task._source.countSteps(task._steps).iterator;
          while (steps.moveNext()) {
            final page = steps.current;
            if (page != null) {
              sealed();
              onPage!(page);
            }
            if (shouldYield()) {
              checkedAt = count;
              await yieldToControls();
              batch.reset();
              exact = known();
              if (exact != null) break;
            }
          }
        }
      }
      if (exact != null) {
        // 前台可能在本节已上报几页后到达，只补差额。
        if (exact != count) onCount?.call(exact - count);
        count = exact;
      } else if (task._txtWindowCount > 0) {
        onExactWindow?.call((
          chapter: input.chapter.ordinal,
          window: window,
          offset: offset,
          windows: windows,
          pages: count,
        ));
      }
      counts.add(count);
      if (task._txtWindowCount > 1) onWindowComplete?.call(count);
    }
    return counts;
  } finally {
    // 计页逐步 await，当前章已停止排版，归还主字体后下一章才能复用。
    if (countFont != null && input.sections == null) task._vertical?.close();
    task.dispose();
  }
}

typedef LayoutRequestForCount = ({
  String bookId,
  int version,
  Chapter chapter,
  ChapterContent? content,
  ChapterSections? sections,
  LayoutOptions options,
});
