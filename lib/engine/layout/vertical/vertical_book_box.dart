import 'package:flutter/painting.dart';

import '../measured_block.dart';

/// 书页转向时只调整盒子的四边，背景图片和内容本身保持直立。
BlockBox rotateBookBox(BlockBox b) {
  final r = b.borderRadius;
  final fractions = b.radiusFractions;
  Radius turn(Radius a) => Radius.elliptical(a.y, a.x);
  return BlockBox(
    background: b.background,
    backgroundImage: b.backgroundImage,
    cloneDecoration: b.cloneDecoration,
    borderTop: b.borderLeft,
    borderRight: b.borderTop,
    borderBottom: b.borderRight,
    borderLeft: b.borderBottom,
    borderColors: [b.borderColors.last, ...b.borderColors.take(3)],
    borderStyles: [b.borderStyles.last, ...b.borderStyles.take(3)],
    borderRadius: BorderRadius.only(
      topLeft: turn(r.bottomLeft),
      topRight: turn(r.topLeft),
      bottomRight: turn(r.topRight),
      bottomLeft: turn(r.bottomRight),
    ),
    radiusFractions: fractions == null
        ? null
        : [
            for (final i in [7, 4, 5, 6, 3, 0, 1, 2]) fractions[i],
          ],
    padTop: b.padLeft,
    padRight: b.padTop,
    padBottom: b.padRight,
    padLeft: b.padBottom,
    shadows: [
      for (final s in b.shadows)
        s.copyWith(offset: Offset(-s.offset.dy, s.offset.dx)),
    ],
  );
}
