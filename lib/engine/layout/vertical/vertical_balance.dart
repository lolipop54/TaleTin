import 'dart:math' as math;
import 'dart:ui';

import '../chapter_paginator.dart';
import 'vertical_page.dart';

/// 连续正文跨过零边距的双页中线时，把剩余宽度分到同段相邻列。
/// 段与段整体移动，原有段距不变。处理后再由最终字框生成批注及选区。
void distributeVerticalRemainder(List<VerticalPiece> pieces, double remaining) {
  if (remaining <= .001 || pieces.length < 2) return;
  final cuts = <int>[];
  for (var i = 1; i < pieces.length; i++) {
    final prev = pieces[i - 1], current = pieces[i];
    if (prev.blockId == current.blockId &&
        prev.rect.center.dx - current.rect.center.dx > .01) {
      cuts.add(i);
    }
  }
  if (cuts.isEmpty) return;
  var n = 0;
  for (var i = cuts.first; i < pieces.length; i++) {
    if (n < cuts.length && cuts[n] == i) n++;
    final p = pieces[i];
    pieces[i] = (
      blockId: p.blockId,
      start: p.start,
      end: p.end,
      rect: p.rect.translate(-remaining * n / cuts.length, 0),
      gapBefore: p.gapBefore,
      ink: p.ink,
    );
  }
}

/// 一条竖列，或不可分割的一组列（浮图与绕图的短列、横排块等）。
class _Strip {
  _Strip(this.band, this.left, this.right, this.heading);
  final int band;
  double left, right;
  bool heading;
  double gap = 0;
  final pieces = <int>[];
  final images = <int>[];
  double get width => right - left;
}

/// 栏高相同，所以只移动排好的列。只扫描待提交的一页，保留断列、字形和原文顺序。
int balanceVerticalBands({
  required List<VerticalPiece> pieces,
  required List<PageFragment> fragments,
  required Set<String> headings,
  required double width,
  required double pitch,
  required int count,
  required int currentBand,
  required double defaultGap,
}) {
  final items = <({int band, Rect rect, int index, bool image})>[];
  void collect(Rect rect, int index, bool image) {
    items.add((
      band: (rect.center.dy / pitch).floor().clamp(0, count - 1),
      rect: rect,
      index: index,
      image: image,
    ));
  }

  for (final (i, piece) in pieces.indexed) {
    final side = piece.ink.sideSpace * piece.rect.width;
    collect(
      Rect.fromLTRB(
        piece.rect.left - side,
        piece.rect.top,
        piece.rect.right + side,
        piece.rect.bottom,
      ),
      i,
      false,
    );
  }
  for (final (i, fragment) in fragments.indexed) {
    if (fragment.imagePlacement case final rect?) collect(rect, i, true);
  }
  items.sort(
    (a, b) => a.band == b.band
        ? b.rect.right.compareTo(a.rect.right)
        : a.band.compareTo(b.band),
  );
  final strips = <_Strip>[];
  for (final item in items) {
    final last = strips.lastOrNull;
    final heading =
        !item.image && headings.contains(pieces[item.index].blockId);
    if (last == null ||
        last.band != item.band ||
        last.left >= item.rect.right - .01) {
      final next = _Strip(item.band, item.rect.left, item.rect.right, heading);
      if (last != null) {
        next.gap = last.band == item.band
            ? math.max(0, last.left - next.right)
            : defaultGap;
      }
      strips.add(next);
    } else {
      last.left = math.min(last.left, item.rect.left);
      last.heading |= heading;
    }
    (item.image ? strips.last.images : strips.last.pieces).add(item.index);
  }
  if (strips.length < 2) return currentBand;

  // 切分点不得把标题留在栏尾。若一整组本来就放不下，保留顺排结果。
  final groups = <({int start, int end, double width})>[];
  for (var i = 0; i < strips.length;) {
    var end = i + 1;
    var occupied = strips[i].width;
    while (end < strips.length && strips[end - 1].heading) {
      occupied += strips[end].gap + strips[end].width;
      end++;
    }
    groups.add((start: i, end: end, width: occupied));
    i = end;
  }
  final target = math.min(count, groups.length);
  if (target <= 1) return currentBand;
  List<int> starts(double limit) {
    final starts = <int>[0];
    var used = 0.0;
    for (final (index, g) in groups.indexed) {
      if (g.width > limit + .001) return const [];
      final gap = strips[g.start].gap;
      if (used > 0 && used + gap + g.width > limit + .001) {
        starts.add(g.start);
        used = 0;
      }
      // 即使列宽差异很大，也要给余下每一栏至少留一组。
      if (used > 0 && groups.length - index == target - starts.length) {
        starts.add(g.start);
        used = 0;
      }
      used += (used > 0 ? gap : 0) + g.width;
    }
    return starts;
  }

  var lo = 0.0, hi = width;
  var best = starts(hi);
  if (best.length != target) return currentBand;
  for (var attempt = 0; attempt < 16 && hi - lo > .02; attempt++) {
    final mid = (lo + hi) / 2;
    final breaks = starts(mid);
    if (breaks.length == target) {
      hi = mid;
      best = breaks;
    } else {
      lo = mid;
    }
  }
  // 最小的上限可能同时允许 4/4/2 和 4/3/3。先从末尾算出剩余栏
  // 最早能从哪一组开始，再在可行区间里选最接近剩余平均宽度的分界。
  final prefix = [0.0];
  for (final g in groups) {
    prefix.add(prefix.last + strips[g.start].gap + g.width);
  }
  double space(int a, int b) =>
      prefix[b] - prefix[a] - strips[groups[a].start].gap;
  var cursor = groups.length;
  final earliest = [cursor];
  for (var n = 1; n < target; n++) {
    final stop = cursor;
    while (cursor > 0 && space(cursor - 1, stop) <= hi + .001) {
      cursor--;
    }
    earliest.add(cursor);
  }
  var first = 0;
  for (var remaining = target - 1; remaining > 0; remaining--) {
    final ideal = space(first, groups.length) / (remaining + 1);
    var cut = math.max(first + 1, earliest[remaining]);
    while (cut < groups.length - remaining) {
      final wider = space(first, cut + 1);
      if (wider > hi + .001 ||
          (wider - ideal).abs() > (space(first, cut) - ideal).abs() + .001) {
        break;
      }
      cut++;
    }
    best[target - remaining] = groups[cut].start;
    first = cut;
  }
  best.add(strips.length);
  for (var band = 0; band < target; band++) {
    var right = width;
    for (var j = best[band]; j < best[band + 1]; j++) {
      final strip = strips[j];
      if (j > best[band]) right -= strip.gap;
      final delta = Offset(right - strip.right, (band - strip.band) * pitch);
      for (final index in strip.pieces) {
        final p = pieces[index];
        pieces[index] = (
          blockId: p.blockId,
          start: p.start,
          end: p.end,
          rect: p.rect.shift(delta),
          gapBefore: p.gapBefore,
          ink: p.ink,
        );
      }
      for (final index in strip.images) {
        final f = fragments[index];
        final rect = f.imagePlacement!.shift(delta);
        fragments[index] = PageFragment(
          block: f.block,
          lineFrom: 0,
          lineTo: 0,
          y: rect.top,
          height: rect.height,
          imagePlacement: rect,
        );
      }
      right -= strip.width;
    }
  }
  return target - 1;
}
