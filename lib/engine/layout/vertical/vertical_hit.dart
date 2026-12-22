import 'dart:math' as math;
import 'dart:ui';

import 'package:characters/characters.dart';
import 'package:flutter/painting.dart' show TextSelection;

import 'vertical_annotations.dart';
import 'vertical_horizontal.dart';
import 'vertical_page.dart';
import 'vertical_typesetting.dart';

/// 仅在交互或高亮时展开本页。缓存随页释放，不给整章逐字建立第二份列表。
final _cache = Expando<List<VerticalPiece>>();

extension VerticalHitGeometry on VerticalPage {
  List<VerticalPiece> get charactersOnPage =>
      _cache[this] ??= _characterBoxes(pieces);

  VerticalPiece? characterAt(Offset point) =>
      charactersOnPage.where((p) => p.rect.contains(point)).firstOrNull;
}

List<VerticalPiece> _characterBoxes(List<VerticalPiece> pieces) {
  final boxes = <VerticalPiece>[];
  for (final piece in pieces) {
    // 列尾空格仍可查到原文页码，但没有可选中或朗读高亮的面积。
    if (piece.rect.isEmpty) continue;
    final previous = boxes.lastOrNull;
    final first = boxes.length;
    boxes.addAll(_split(piece, piece.ink, 1));
    if (piece.gapBefore <= 0 || previous == null || first == boxes.length) {
      continue;
    }
    final current = boxes[first];
    final a = previous.rect, b = current.rect;
    // 同一列相邻字平分补出的字距，拖手柄不会落空，整句高亮也不会断开。
    // 只扩展交互区域，不改变字形绘制位置或覆盖图片、换列和换段的空白。
    if ((b.top - a.bottom - piece.gapBefore).abs() < .0001 &&
        a.left == b.left &&
        a.right == b.right &&
        previous.blockId == current.blockId &&
        previous.end == current.start) {
      final middle = (a.bottom + b.top) / 2;
      boxes[first - 1] = _box(
        previous,
        Rect.fromLTRB(a.left, a.top, a.right, middle),
      );
      boxes[first] = _box(
        current,
        Rect.fromLTRB(b.left, middle, b.right, b.bottom),
      );
    }
  }
  return boxes;
}

Iterable<VerticalPiece> _split(
  VerticalPiece p,
  VerticalInk ink,
  double scale,
) sync* {
  final rect = p.rect;
  if (ink is VerticalPaddingInk) {
    yield* _split(_box(p, ink.content(rect)), ink.inner, scale);
  } else if (ink is VerticalStyleInk) {
    yield* _split(p, ink.inner, scale);
  } else if (ink is VerticalDecoratedInk) {
    yield* _split(p, ink.inner, scale);
  } else if (ink is VerticalScaledInk) {
    yield* _split(p, ink.inner, scale * ink.scale);
  } else if (ink is VerticalScriptInk) {
    // 上下标的缩放绕本列中心进行，横向位移与绘制共用常量。
    yield* _split(
      _box(p, ink.bounds(rect)),
      ink.inner,
      scale * ink.scriptScale,
    );
  } else if (ink is VerticalRubyInk) {
    for (final units in [ink.base, ink.label]) {
      final box = identical(units, ink.base) ? rect : ink.labelBox(rect);
      yield* _ruby(p, units, box, scale);
    }
  } else if (ink is VerticalTextInk &&
      ink.text.length > 1 &&
      p.end - p.start == ink.text.length) {
    // 先按原来的横排字形取得字素盒，再应用与 paint 相同的居中、压缩和旋转。
    final painter = ink.painter(const Color(0xff000000));
    try {
      final cap = ink.sideways ? rect.height : rect.width;
      final factor = math.min(scale, cap / math.max(painter.width, .001));
      var offset = 0;
      for (final cluster in ink.text.characters) {
        final end = offset + cluster.length;
        final boxes = painter.getBoxesForSelection(
          TextSelection(baseOffset: offset, extentOffset: end),
        );
        if (boxes.isNotEmpty) {
          final bounds = boxes
              .map((b) => b.toRect())
              .reduce((a, b) => a.expandToInclude(b));
          final center = ink is HorizontalLineInk
              ? rect.left + painter.width * factor / 2
              : rect.center.dx;
          final min = (bounds.left - painter.width / 2) * factor;
          final max = (bounds.right - painter.width / 2) * factor;
          final r = ink.sideways
              ? Rect.fromLTRB(
                  rect.left,
                  rect.center.dy + min,
                  rect.right,
                  rect.center.dy + max,
                )
              : Rect.fromLTRB(
                  center + min,
                  rect.top,
                  center + max,
                  rect.bottom,
                );
          yield (
            blockId: p.blockId,
            start: p.start + offset,
            end: p.start + end,
            rect: r,
            gapBefore: 0.0,
            ink: ink,
          );
        }
        offset = end;
      }
    } finally {
      painter.dispose();
    }
  } else {
    yield p;
  }
}

VerticalPiece _box(VerticalPiece piece, Rect rect) => (
  blockId: piece.blockId,
  start: piece.start,
  end: piece.end,
  rect: rect,
  gapBefore: piece.gapBefore,
  ink: piece.ink,
);

Iterable<VerticalPiece> _ruby(
  VerticalPiece p,
  List<VerticalUnit> units,
  Rect box,
  double scale,
) sync* {
  final length = units.fold(0.0, (n, u) => n + u.advance);
  if (length <= 0) return;
  final factor = math.min(scale, box.height / length);
  var y = box.center.dy - length * factor / 2;
  for (final u in units) {
    final height = u.advance * factor;
    yield* _split(
      (
        blockId: p.blockId,
        start: u.start,
        end: u.end,
        rect: Rect.fromLTWH(box.left, y, box.width, height),
        gapBefore: 0.0,
        ink: u.ink,
      ),
      u.ink,
      factor,
    );
    y += height;
  }
}
