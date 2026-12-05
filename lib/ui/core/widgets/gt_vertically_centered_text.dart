import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 按文字实际占用的高度和相邻图标对齐。
class GtVerticallyCenteredText extends StatelessWidget {
  const GtVerticallyCenteredText(this.label, {super.key, this.style});

  final String label;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final textStyle = style ?? DefaultTextStyle.of(context).style;
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    const heightBehavior = TextHeightBehavior(
      leadingDistribution: TextLeadingDistribution.even,
    );
    final painter = TextPainter(
      text: TextSpan(text: label, style: textStyle),
      textDirection: direction,
      textScaler: scaler,
      textHeightBehavior: heightBehavior,
      locale: locale,
      maxLines: 1,
    )..layout();
    final boxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: label.length),
    );
    // 中文系统字体的行框上下留白可能不同，居中时以文字范围为准。
    final shift = boxes.isEmpty
        ? 0.0
        : (painter.height -
                  boxes.map((box) => box.top).reduce(math.min) -
                  boxes.map((box) => box.bottom).reduce(math.max)) /
              2;
    painter.dispose();
    return Transform.translate(
      offset: Offset(0, shift),
      child: Text(
        label,
        style: textStyle,
        textDirection: direction,
        textScaler: scaler,
        textHeightBehavior: heightBehavior,
        locale: locale,
        maxLines: 1,
      ),
    );
  }
}
