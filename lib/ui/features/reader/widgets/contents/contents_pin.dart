import 'package:flutter/material.dart';

import '../../../../core/theme/gt_tokens.dart';

/// 两种状态用同一条圆角轮廓，短针端点也取圆头。
class ContentsPin extends StatelessWidget {
  const ContentsPin({super.key, required this.pinned, required this.onPressed});

  final bool pinned;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    label: pinned ? '取消固定目录' : '固定目录',
    toggled: pinned,
    child: IconButton(
      key: const ValueKey('desktop-contents-pin'),
      onPressed: onPressed,
      icon: CustomPaint(
        size: const Size.square(22),
        painter: _PinPainter(
          pinned,
          pinned
              ? context.gtColors.actionPrimary
              : context.gtColors.textSecondary,
        ),
      ),
    ),
  );
}

class _PinPainter extends CustomPainter {
  const _PinPainter(this.pinned, this.color);
  final bool pinned;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.translate(size.width / 2, size.height / 2);
    if (!pinned) canvas.rotate(.47);
    final head = Path()
      ..moveTo(-3.4, -8)
      ..quadraticBezierTo(-5, -8, -5, -6.5)
      ..quadraticBezierTo(-5, -5.4, -3.6, -5)
      ..lineTo(-3.2, -1.8)
      ..quadraticBezierTo(-3.2, -1, -4.7, .1)
      ..quadraticBezierTo(-6.3, 1.3, -6.3, 3)
      ..quadraticBezierTo(-6.3, 4, -5.1, 4)
      ..lineTo(5.1, 4)
      ..quadraticBezierTo(6.3, 4, 6.3, 3)
      ..quadraticBezierTo(6.3, 1.3, 4.7, .1)
      ..quadraticBezierTo(3.2, -1, 3.2, -1.8)
      ..lineTo(3.6, -5)
      ..quadraticBezierTo(5, -5.4, 5, -6.5)
      ..quadraticBezierTo(5, -8, 3.4, -8)
      ..close();
    canvas.drawLine(const Offset(0, 4), const Offset(0, 8.6), paint);
    if (pinned) canvas.drawPath(head, paint);
    canvas.drawPath(head, paint..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(_PinPainter old) =>
      old.color != color || old.pinned != pinned;
}
