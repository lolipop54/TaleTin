import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/theme/gt_tokens.dart';

/// 窄版上下排，宽版左边是短笺、右边是赞赏码。分隔线跟随实际内容高度。
class AppreciationPaper extends SingleChildRenderObjectWidget {
  AppreciationPaper({
    super.key,
    required this.wide,
    required this.dark,
    required Widget illustration,
    required Widget letter,
    required Widget code,
  }) : super(
         child: Column(
           mainAxisSize: MainAxisSize.min,
           crossAxisAlignment: CrossAxisAlignment.stretch,
           children: [
             illustration,
             if (wide)
               Row(
                 children: [
                   Expanded(flex: 63, child: letter),
                   Expanded(flex: 37, child: code),
                 ],
               )
             else ...[
               letter,
               code,
             ],
           ],
         ),
       );

  final bool wide, dark;

  @override
  RenderAppreciationPaper createRenderObject(BuildContext context) =>
      RenderAppreciationPaper(wide, dark);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderAppreciationPaper renderObject,
  ) {
    renderObject.update(wide, dark);
  }
}

class RenderAppreciationPaper extends RenderProxyBox {
  RenderAppreciationPaper(this._wide, this._dark);

  bool _wide, _dark;

  void update(bool wide, bool dark) {
    if (_wide == wide && _dark == dark) return;
    _wide = wide;
    _dark = dark;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // Column 最后一项是窄版的赞赏码或宽版的整行。直接读取本帧布局，
    // 不需要预估文字高度，也不用等下一帧再移动缺口。
    final column = child! as RenderFlex;
    final top = size.height - column.lastChild!.size.height;
    final colors = _dark ? GtPalette.letterDark : GtPalette.letterLight;
    final width = size.width, height = size.height;
    const cut = 10.0;
    final center = width * .63;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(18)),
      );
    // 从轮廓里减掉圆，描边就会沿弧线转弯，开口处不再留下直线。
    final holes = Path();
    for (final point
        in _wide
            ? [Offset(center, height)]
            : [Offset(0, top), Offset(width, top)]) {
      holes.addOval(Rect.fromCircle(center: point, radius: cut));
    }
    final outline = Path.combine(PathOperation.difference, path, holes);
    context.pushClipPath(
      needsCompositing,
      offset,
      Offset.zero & size,
      outline,
      (ctx, origin) {
        ctx.canvas.drawRect(origin & size, Paint()..color = colors.paper);
        super.paint(ctx, origin);
        final canvas = ctx.canvas;
        canvas.save();
        canvas.translate(origin.dx, origin.dy);
        final pen = Paint()
          ..color = colors.seam
          ..strokeWidth = 1;
        final end = (_wide ? height : width) - cut;
        for (double pos = _wide ? top + 22 : cut; pos < end; pos += 10) {
          final next = math.min(pos + 5, end);
          canvas.drawLine(
            _wide ? Offset(center, pos) : Offset(pos, top),
            _wide ? Offset(center, next) : Offset(next, top),
            pen,
          );
        }
        // 描边只露出轮廓以内的一半，实宽 1dp。
        canvas.drawPath(
          outline,
          pen
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = colors.outline,
        );
        canvas.restore();
      },
    );
  }
}
