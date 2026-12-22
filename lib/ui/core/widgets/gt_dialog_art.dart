import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';

/// 插画只表达情境，不根据按钮文字推断操作，也不改变操作逻辑。
enum GtDialogKind {
  confirm,
  create,
  edit,
  delete,
  warning,
  restore,
  download;

  Color color(bool dark) => switch (this) {
    delete => dark ? GtPalette.dangerDark : GtPalette.danger,
    warning || restore => dark ? GtPalette.warningDark : GtPalette.warning,
    _ => dark ? GtPalette.primaryDark : GtPalette.primary,
  };
}

/// 在同一个书页底图上按用途绘制提示图案；无需异步加载插画。
class GtDialogArt extends CustomPainter {
  const GtDialogArt({required this.kind, required this.dark});
  final GtDialogKind kind;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.shortestSide / 80);
    final ink = kind.color(dark);
    final paper = dark ? GtPalette.dialogPaperDark : GtPalette.dialog;
    final brush = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void fill(Path path, Color color) => canvas.drawPath(
      path,
      brush
        ..style = PaintingStyle.fill
        ..color = color,
    );
    void stroke(Path path, double width, Color color) => canvas.drawPath(
      path,
      brush
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
    void dot(double x, double y, double radius, Color color) =>
        canvas.drawCircle(
          Offset(x, y),
          radius,
          brush
            ..style = PaintingStyle.fill
            ..color = color,
        );
    const center = Offset(40, 40);
    dot(
      40,
      40,
      39,
      Color.alphaBlend(ink.withValues(alpha: dark ? .08 : .10), paper),
    );
    canvas.drawCircle(
      center,
      38.5,
      brush
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: dark ? .2 : .94),
    );
    dot(59, 20, 5.8, GtPalette.dialogSun.withValues(alpha: .8));
    for (final p in [const Offset(17, 23), const Offset(25, 18)]) {
      stroke(
        Path()
          ..moveTo(p.dx, p.dy)
          ..relativeLineTo(3, 1.5)
          ..relativeLineTo(3, -2.5),
        .8,
        ink.withValues(alpha: .68),
      );
    }
    // 两道淡山脊向圆外延伸。
    for (final offset in [0.0, 9.0]) {
      fill(
        Path()
          ..moveTo(-19, 68 + offset)
          ..lineTo(3, 53 + offset)
          ..lineTo(9, 56 + offset)
          ..lineTo(21, 44 + offset)
          ..lineTo(37, 58 + offset)
          ..lineTo(60, 40 + offset)
          ..lineTo(83, 62 + offset)
          ..lineTo(56, 71 + offset)
          ..lineTo(28, 65 + offset)
          ..close(),
        ink.withValues(alpha: dark ? .08 : .09),
      );
    }
    final cover = Path()
      ..moveTo(17, 45)
      ..quadraticBezierTo(29, 43, 40, 49)
      ..quadraticBezierTo(51, 43, 63, 45)
      ..lineTo(63, 62)
      ..quadraticBezierTo(51, 59, 40, 65)
      ..quadraticBezierTo(29, 59, 17, 62)
      ..close();
    fill(cover, ink);
    for (final flip in [false, true]) {
      canvas.save();
      if (flip) {
        canvas.translate(80, 0);
        canvas.scale(-1, 1);
      }
      final page = Path()
        ..moveTo(40, 46)
        ..quadraticBezierTo(31, 40, 20, 41)
        ..lineTo(20, 57)
        ..quadraticBezierTo(30, 56, 40, 62)
        ..close();
      fill(page, paper);
      stroke(page, 1.2, ink);
      for (final y in [45.0, 49.0, 53.0]) {
        stroke(
          Path()
            ..moveTo(24, y)
            ..quadraticBezierTo(31, y, 36, y + 3),
          .9,
          ink.withValues(alpha: .48),
        );
      }
      canvas.restore();
    }

    switch (kind) {
      case GtDialogKind.confirm:
        stroke(
          Path()
            ..moveTo(30, 29)
            ..lineTo(37, 36)
            ..lineTo(52, 19),
          4.3,
          ink,
        );
      case GtDialogKind.create:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(28, 24, 24, 17),
            const Radius.circular(3),
          ),
          brush
            ..style = PaintingStyle.fill
            ..color = ink,
        );
        fill(
          Path()
            ..moveTo(28, 30)
            ..lineTo(28, 21)
            ..lineTo(38, 21)
            ..lineTo(43, 26)
            ..close(),
          ink,
        );
        stroke(
          Path()
            ..moveTo(35, 32)
            ..lineTo(45, 32)
            ..moveTo(40, 27)
            ..lineTo(40, 37),
          2,
          paper,
        );
      case GtDialogKind.edit:
        fill(
          Path()
            ..moveTo(30, 39)
            ..lineTo(32, 32)
            ..lineTo(48, 16)
            ..lineTo(53, 21)
            ..lineTo(37, 37)
            ..close(),
          ink,
        );
        stroke(
          Path()
            ..moveTo(44, 20)
            ..relativeLineTo(5, 5),
          1.2,
          paper,
        );
      case GtDialogKind.restore:
        stroke(
          Path()
            ..moveTo(31, 25)
            ..cubicTo(36, 14, 53, 20, 51, 31)
            ..quadraticBezierTo(49, 41, 36, 37)
            ..moveTo(30, 19)
            ..lineTo(30, 26)
            ..lineTo(37, 26),
          3,
          ink,
        );
        stroke(
          Path()
            ..moveTo(41, 23)
            ..lineTo(41, 29)
            ..lineTo(45, 31),
          1.7,
          ink,
        );
      case GtDialogKind.download:
        stroke(
          Path()
            ..moveTo(33, 34)
            ..cubicTo(23, 34, 24, 22, 32, 23)
            ..cubicTo(35, 11, 50, 14, 50, 23)
            ..cubicTo(60, 23, 58, 34, 48, 34),
          2.2,
          ink,
        );
        stroke(
          Path()
            ..moveTo(40, 24)
            ..lineTo(40, 39)
            ..moveTo(34, 33)
            ..lineTo(40, 39)
            ..lineTo(46, 33),
          2.8,
          ink,
        );
      case GtDialogKind.delete:
      case GtDialogKind.warning:
        fill(
          Path()
            ..moveTo(37, 20)
            ..quadraticBezierTo(40, 16, 43, 20)
            ..lineTo(41.5, 33)
            ..quadraticBezierTo(40, 35, 38.5, 33)
            ..close(),
          ink,
        );
        dot(40, 38, 2.2, ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(GtDialogArt old) => old.kind != kind || old.dark != dark;
}
