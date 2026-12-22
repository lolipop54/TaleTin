import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../engine/layout/chapter_paginator.dart';
import '../../../../engine/layout/book_background.dart';
import '../../../../engine/layout/scroll_chapter.dart';
import '../../../core/theme/paper_bar_colors.dart';
import '../../../core/theme/reading_theme.dart';
import '../view_models/scroll_window.dart';
import 'book_box_paint.dart';
import 'book_paper.dart';
import 'scroll_resources.dart';
import 'page_information.dart';
import 'book_colors.dart';

final _cellAreas = Expando<Map<ScrollCell, Map<int, Rect>>>();

/// 滚动列表按小块显示，但背景的定位与 cover 尺寸必须属于完整容器，
/// 不能在每段正文重新从图顶开始。缓存只依附于本次测量结果。
Map<int, Rect> scrollBackgroundAreas(ScrollChapter chapter, ScrollCell cell) {
  final areas = _cellAreas[chapter] ??= (() {
    final result = <int, Rect>{};
    final ids = <ScrollCell, Set<int>>{};
    for (var i = 0; i < chapter.cells.length; i++) {
      final current = chapter.cells[i], start = chapter.starts[i];
      final fragments = current.table.isNotEmpty
          ? current.table
          : [
              PageFragment(
                block: current.measured,
                lineFrom: current.from,
                lineTo: current.to,
                y: current.gap,
                height: current.paintHeight,
              ),
            ];
      for (final fragment in fragments) {
        for (final frame in backgroundFrames(
          fragment.block,
          includePlainBox: true,
        )) {
          final part = containerBackgroundPart(fragment, frame);
          if (part == null) continue;
          (ids[current] ??= {}).add(frame.elementId);
          final rect = part.$1.shift(Offset(0, start));
          result[frame.elementId] =
              result[frame.elementId]?.expandToInclude(rect) ?? rect;
        }
      }
    }
    // 每格只使用穿过它的容器。长章滚动时不再为新出现的每段复制全章所有背景框。
    return {
      for (var i = 0; i < chapter.cells.length; i++)
        if (ids[chapter.cells[i]] case final used?)
          chapter.cells[i]: {
            for (final id in used)
              id: result[id]!.shift(Offset(0, -chapter.starts[i])),
          },
    };
  })();
  return areas[cell] ?? const {};
}

/// html/body 的背景传播到整张纸面；滚动时跟随它所属的章节，跨章不串图。
class ScrollCssBackgroundPainter extends CustomPainter {
  ScrollCssBackgroundPainter(this.window, this.resources, this.theme)
    : super(repaint: Listenable.merge([window.controller, resources]));
  final ScrollWindow window;
  final ScrollResources resources;
  final ReadingTheme theme;

  Iterable<(ScrollChapter, Rect)> _visibleChapters(Rect paper) sync* {
    final options = window.options;
    if (options == null || window.entries.isEmpty) return;
    final offset = window.controller.hasClients
        ? window.controller.offset
        : 0.0;
    var before = 0.0;
    var seamInset = 0.0;
    final entries = window.entries;
    for (var i = 0; i < entries.length;) {
      final entry = entries[i++];
      var after = before + entry.layout.height;
      // 长章拆开准备时仍共用同一张章底图，交界只在真实章首出现。
      while (i < entries.length && entries[i].index == entry.index) {
        after += entries[i++].layout.height;
      }
      final top = entry.chapterStart
          ? paper.top + before - offset + seamInset
          : math.min(paper.top + before - offset, paper.top);
      if (top >= paper.bottom) break;
      final tail = entries[i - 1];
      // 上一章用主题纸时也可能紧接有底图的一章。页眉较高时，
      // 让接缝至少落到上一章最后一个字下面。
      seamInset = entry.layout.paperBox == null
          ? math.max(
              0,
              options.scrollContentTop -
                  (tail.layout.cells.lastOrNull?.endGap ?? 0),
            )
          : 0;
      final bottom = paper.top + after - offset + seamInset;
      final chapter = Rect.fromLTRB(
        paper.left,
        top,
        paper.right,
        !tail.chapterEnd || (i == entries.length && window.reachesBookEnd)
            ? math.max(bottom, paper.bottom)
            : bottom,
      );
      if (chapter.overlaps(paper)) yield (entry.layout, chapter);
      before = after;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final options = window.options;
    if (options == null) return;
    final paper = readingPaperBounds(size, edges: options.settings.bookEdges);
    for (final (chapter, extent) in _visibleChapters(paper)) {
      final box = chapter.paperBox;
      if (box == null) continue;
      final area = scrollPaperArea(
        extent,
        paper,
        imageHeight: chapter.paperImageHeight,
      );
      paintBookBoxRect(
        canvas,
        extent.intersect(paper),
        box,
        theme,
        images: resources.backgroundInfo,
        backgroundArea: area,
        clipSingleBackgroundPage: true,
      );
    }
  }

  PaperBarColors paperBars(Size size, PaperBarColors fallback) {
    final options = window.options;
    if (options == null) return fallback;
    final paper = readingPaperBounds(size, edges: options.settings.bookEdges);
    var (:top, :bottom) = fallback;
    for (final (chapter, extent) in _visibleChapters(paper)) {
      if (extent.top > paper.top && extent.bottom < paper.bottom) continue;
      final colors = resources.paperBarsOf(chapter, theme, paper.size);
      if (colors == null) continue;
      if (extent.top <= paper.top) top = colors.top;
      if (extent.bottom >= paper.bottom) bottom = colors.bottom;
    }
    return (top: top, bottom: bottom);
  }

  @override
  bool shouldRepaint(ScrollCssBackgroundPainter old) => true;
}

/// 只有章纸实际滚动时才重新画外沿。当前上下两章同屏时沿用
/// 各章自己的裁切和偏移，不从正文截图取样，也不把两章画成同一种纸。
class ScrollBookEdgePainter extends CustomPainter {
  ScrollBookEdgePainter(this.theme, this.chapter) : super(repaint: chapter);
  final ReadingTheme theme;
  final ScrollCssBackgroundPainter? chapter;

  @override
  void paint(Canvas canvas, Size size) {
    final paper = readingPaperBounds(size, edges: true);
    paintBookPaper(
      canvas,
      size,
      theme.background,
      paintPaper: false,
      edgePaper: theme.texture == null && chapter == null
          ? null
          : (canvas, left) {
              paintReadingEdge(
                canvas,
                paper,
                left,
                theme.background,
                theme.texture?.image,
              );
              chapter?.paint(canvas, size);
            },
    );
  }

  @override
  bool shouldRepaint(ScrollBookEdgePainter old) =>
      old.theme != theme || old.chapter != chapter;
}

/// 底图先随章首上移，满屏时固定。章尾进入屏幕时同下一张首尾相接。
Rect scrollPaperArea(Rect chapter, Rect viewport, {double? imageHeight}) {
  // 长幅卷首原画保留自己的画幅，普通章底图以整张纸确定大小。
  final height = imageHeight ?? viewport.height;
  // 每张分页都有同一章纸。长幅原画先滚到图底，再停到下一章接上。
  final top = pinnedPaperStart(
    chapter.top,
    chapter.bottom,
    viewport.bottom,
    height,
  );
  return Rect.fromLTWH(chapter.left, top, chapter.width, height);
}

/// 滚动中只有跨入不同底色的章节才需要改变信息栏的文字颜色。
PageInformation scrollInformation(
  PageInformation info,
  ScrollWindow window,
  ScrollResources resources,
  ReadingTheme theme,
) {
  final options = window.options;
  final chapter =
      window.visible()?.entry.layout ?? window.entries.firstOrNull?.layout;
  if (options == null || chapter == null) return info;
  final backdrop = resources.backdropOf(chapter, options, theme);
  final color = adaptInk(
    info.color,
    backdrop,
    backdrop.computeLuminance() < .4 ? const Color(0xffeeeeee) : info.color,
  );
  return info.color == color ? info : info.withColor(color);
}
