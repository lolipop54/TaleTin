import 'dart:ui' as ui;

import 'package:characters/characters.dart';
import 'package:flutter/painting.dart';

import '../../../../../engine/layout/text_flow_rules.dart';
import '../../../../../engine/layout/vertical/vertical_page.dart';
import '../../../../../engine/layout/vertical/vertical_typesetting.dart';

typedef SpineTitleCell = ({VerticalTextInk ink, double advance});

/// 单列书名。所有尺寸都在书脊投影之前计算，只在生成印刷缓存时执行。
class SpineTitle {
  SpineTitle._(this.cells, this.height, this.em);

  final List<SpineTitleCell> cells;
  final double height;
  final double em;
  static final _spaces = RegExp(r'\s+');
  static const _open = '${TextFlowRules.opening}([{﹃﹁';

  factory SpineTitle.layout(String title, TextStyle style, double available) {
    final em = style.fontSize!;
    // 书架沿用 Flutter 的界面字体和缺字回退，不为每本书加载正文字库。
    final units = verticalUnits(
      title.trim().replaceAll(_spaces, ' '),
      style,
      null,
      const [],
      0,
    );
    final cells = <SpineTitleCell>[];
    final gap = em * .14;
    var height = 0.0;
    for (final unit in units) {
      // 未提供原生字库时，阅读器返回按字素或完整侧排字串分组的文字。
      final ink = unit.ink as VerticalTextInk;
      final next = height + (cells.isEmpty ? 0 : gap) + unit.advance;
      if (next > available) {
        final dots = VerticalTextInk('…', style, sideways: true);
        final reserve = dots.width;
        // 为省略号退回完整的排版单元，避免留下开括号或空格。
        while (cells.isNotEmpty && height + gap + reserve > available) {
          final removed = cells.removeLast();
          height -= removed.advance + (cells.isEmpty ? 0 : gap);
        }
        // 若书名开头只有书名号等开标点，给紧接着的超长英文首词留出前缀。
        if (cells.every((c) => _open.contains(c.ink.text))) {
          final first = units[cells.length].ink as VerticalTextInk;
          if (first.sideways && !_open.contains(first.text)) {
            final room =
                available - height - (cells.isEmpty ? gap : 2 * gap) - reserve;
            final prefix = _prefix(first.text, style, room);
            if (prefix != null) {
              height += (cells.isEmpty ? 0 : gap) + prefix.advance;
              cells.add(prefix);
            }
          }
        }
        while (cells.isNotEmpty) {
          final text = cells.last.ink.text;
          if (text.trim().isNotEmpty && !_open.contains(text.characters.last)) {
            break;
          }
          final removed = cells.removeLast();
          height -= removed.advance + (cells.isEmpty ? 0 : gap);
        }
        if (cells.isEmpty) height = 0;
        if (reserve <= available) {
          height += (cells.isEmpty ? 0 : gap) + reserve;
          cells.add((ink: dots, advance: reserve));
        }
        break;
      }
      cells.add((ink: ink, advance: unit.advance));
      height = next;
    }
    return SpineTitle._(cells, height, em);
  }

  static SpineTitleCell? _prefix(String text, TextStyle style, double limit) {
    final clusters = text.characters.toList();
    var lo = 1, hi = clusters.length;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final ink = VerticalTextInk(
        clusters.take(mid).join(),
        style,
        sideways: true,
      );
      final width = ink.width;
      if (width <= limit) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    while (hi > 0 && _open.contains(clusters[hi - 1])) {
      hi--;
    }
    if (hi == 0) return null;
    final ink = VerticalTextInk(
      clusters.take(hi).join(),
      style,
      sideways: true,
    );
    return (ink: ink, advance: ink.width);
  }

  void paint(Canvas canvas, Offset center, Color color) {
    final brush = Paint()..color = color;
    const vertical = [ui.FontFeature('vert')];
    var y = center.dy - height / 2;
    for (final cell in cells) {
      final rect = Rect.fromLTWH(center.dx - em / 2, y, em, cell.advance);
      final ink = cell.ink;
      if (ink.sideways) {
        // 包括括号、书名号和连续西文。已经转向的字形不能再应用 vert。
        ink.paint(canvas, rect, brush);
      } else if ('、。，．'.contains(ink.text)) {
        // 简中横排点号在字框左下角，直排移至右上角。
        ink.paint(canvas, rect.shift(Offset(em * .5, -em * .55)), brush);
      } else {
        final upright = VerticalTextInk(
          ink.text,
          ink.style.copyWith(fontFeatures: vertical),
        );
        upright.paint(canvas, rect, brush);
      }
      y += cell.advance + em * .14;
    }
  }
}
