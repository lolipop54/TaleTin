import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';

class StatisticsCard extends StatelessWidget {
  const StatisticsCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(GtSpacing.s4),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  static Color backgroundOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? context.gtColors.surface
      : GtPalette.navigationBackground;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: backgroundOf(context),
      borderRadius: const BorderRadius.all(Radius.circular(6)),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark ? .24 : .09,
          ),
          offset: const Offset(0, 2),
          blurRadius: 4,
        ),
      ],
    ),
    child: child,
  );
}

class StatisticsSectionTitle extends StatelessWidget {
  const StatisticsSectionTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -4,
          right: -15,
          bottom: -1,
          height: 16,
          child: CustomPaint(
            painter: _TitleBrush(colors.actionPrimary, colors.canvas),
          ),
        ),
        Text(
          title,
          style: TextStyle(
            fontSize: 17,
            height: 1.35,
            fontWeight: FontWeight.w700,
            color: colors.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _TitleBrush extends CustomPainter {
  const _TitleBrush(this.ink, this.paper);

  final Color ink;
  final Color paper;

  // 一笔连续转折的轮廓，收锋另画成自然分叉的毫丝和顺势留白。
  static final _body = Path()
    ..moveTo(.5, 11.8)
    ..cubicTo(3.5, 8.8, 7.1, 4.8, 12.8, 3)
    ..cubicTo(19.6, .2, 24.7, .5, 30.5, 2.8)
    ..cubicTo(36.1, 4.9, 41.1, 8.3, 46.8, 8.2)
    ..cubicTo(53.7, 8.4, 56.8, 2.4, 64.5, 2.2)
    ..cubicTo(71.6, 1, 76.2, 7.1, 82.9, 7.3)
    ..cubicTo(90.9, 7.9, 98.5, 1.5, 105, 1.8)
    ..cubicTo(103.7, 2.6, 102.1, 3.2, 100.4, 4.4)
    ..cubicTo(96.4, 7.6, 91.2, 10.3, 85.4, 11.4)
    ..cubicTo(76.6, 13.2, 71.2, 7.2, 65, 8.8)
    ..cubicTo(58.1, 10.3, 54.8, 15.2, 47.4, 15.5)
    ..cubicTo(39.6, 15.7, 33, 8.6, 26, 7.8)
    ..cubicTo(17.7, 6.4, 11.7, 12.9, 4, 13.3)
    ..cubicTo(2.5, 13.4, 1.1, 13, 0, 12.6)
    ..close();

  static final _bristles = Path()
    ..moveTo(78, 8.1)
    ..cubicTo(89, 8.4, 99, 1.3, 111, .6)
    ..cubicTo(102, 2.1, 96, 7.5, 85, 9.4)
    ..close()
    ..moveTo(82, 9.1)
    ..cubicTo(93, 8.7, 105, 4.6, 113, 5.5)
    ..cubicTo(103, 6.5, 95, 9.4, 88, 10.4)
    ..close()
    ..moveTo(78, 10.3)
    ..cubicTo(88, 11, 99, 8.8, 108, 9.5)
    ..cubicTo(98, 10.3, 90, 12.5, 82, 11.6)
    ..close()
    ..moveTo(72, 10.5)
    ..cubicTo(79, 11.4, 90, 11.9, 103, 12.7)
    ..cubicTo(91, 13.1, 81, 12.6, 76, 12)
    ..close();

  static final _faintInk = Path()
    ..moveTo(53, 12.5)
    ..quadraticBezierTo(62, 8, 69, 8.4)
    ..quadraticBezierTo(65, 9, 58, 12.3)
    ..lineTo(54, 13.1)
    ..close()
    ..moveTo(5, 9.8)
    ..quadraticBezierTo(15, 2.9, 24, 3.2)
    ..quadraticBezierTo(18, 3.8, 8, 10.1)
    ..close();

  static final _dryGaps = Path()
    ..moveTo(77.2, 8.7)
    ..cubicTo(85.4, 11.1, 93.4, 7.2, 98.4, 5.6)
    ..cubicTo(94.4, 8.4, 87.1, 11.6, 79.2, 9.8)
    ..close()
    ..moveTo(91.8, 6.5)
    ..quadraticBezierTo(97.5, 2.6, 102.4, 2.4)
    ..quadraticBezierTo(98.2, 4.5, 91.8, 6.5)
    ..close()
    ..moveTo(39.7, 10.7)
    ..quadraticBezierTo(45.9, 13.6, 52.3, 10.6)
    ..quadraticBezierTo(47.3, 14, 40.8, 12)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 113, size.height / 16);
    final paint = Paint();
    canvas.drawPath(_bristles, paint..color = ink.withValues(alpha: .16));
    canvas.drawPath(
      _body,
      paint..color = Color.alphaBlend(ink.withValues(alpha: .19), paper),
    );
    canvas.drawPath(_faintInk, paint..color = paper.withValues(alpha: .38));
    canvas.drawPath(_dryGaps, paint..color = paper.withValues(alpha: .77));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TitleBrush oldDelegate) =>
      ink != oldDelegate.ink || paper != oldDelegate.paper;
}
