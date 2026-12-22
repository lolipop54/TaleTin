import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';

const _pageStroke = .5;

/// 封面正面和侧面的书页共用整本高度。只画露出的几条页边，滚动时不复制封面图片。
class BookBinding extends StatelessWidget {
  const BookBinding({super.key, required this.child, required this.radius});
  final Widget child;

  @visibleForTesting
  void recordCorner(Canvas canvas, Size size, bool dark) =>
      _TurnedCorner(dark, radius)._record(canvas, size);

  final double radius;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return CustomPaint(
      painter: _PageEdges(dark, radius),
      child: FractionallySizedBox(
        widthFactor: GtSize.bookFaceFraction,
        alignment: Alignment.centerLeft,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: CustomPaint(
            foregroundPainter: _TurnedCorner(dark, radius),
            child: child,
          ),
        ),
      ),
    );
  }
}

// 同尺寸书封复用原来的矢量绘制指令。只保留最近一个尺寸，窗口缩放时释放旧指令。
class _BindingDrawing {
  (Size, bool, double)? _key;
  ui.Picture? _picture;

  void paint(
    Canvas canvas,
    Size size,
    bool dark,
    double radius,
    void Function(Canvas, Size) record,
  ) {
    if (size.isEmpty) return;
    final key = (size, dark, radius);
    if (_key != key) {
      final recorder = ui.PictureRecorder();
      record(Canvas(recorder), size);
      _picture?.dispose();
      _picture = recorder.endRecording();
      _key = key;
    }
    canvas.drawPicture(_picture!);
  }
}

class _PageEdges extends CustomPainter {
  const _PageEdges(this.dark, this.radius);
  final bool dark;
  final double radius;

  static final _drawing = _BindingDrawing();

  @override
  void paint(Canvas canvas, Size size) =>
      _drawing.paint(canvas, size, dark, radius, _record);

  void _record(Canvas canvas, Size size) {
    final outline = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas.drawShadow(
      Path()..addRRect(outline),
      dark ? Colors.black : GtPalette.bookShadow,
      4,
      false,
    );
    final width = size.width * (1 - GtSize.bookFaceFraction);
    final ink = Paint();
    final paper = dark ? GtPalette.bookPaperDark : GtPalette.bookPaper;
    final rule = dark ? GtPalette.bookEdgeDark : GtPalette.bookEdge;
    // 页边由外向内绘制，左边藏在封面下方，圆角随封面变化。
    for (var i = 0; i < GtSize.bookPageLayers; i++) {
      final right = size.width - width * i / GtSize.bookPageLayers;
      final leaf = Rect.fromLTRB(
        size.width - width - radius * 2,
        0,
        right,
        size.height,
      );
      final shape = RRect.fromRectAndRadius(leaf, Radius.circular(radius));
      canvas.drawRRect(
        shape,
        ink
          ..style = PaintingStyle.fill
          ..color = paper,
      );
      canvas.drawRRect(
        shape.deflate(_pageStroke / 2),
        ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = _pageStroke
          ..color = rule,
      );
    }
  }

  @override
  bool shouldRepaint(_PageEdges old) =>
      old.dark != dark || old.radius != radius;
}

/// 把上沿折入的长度当作 1，所有封面复用同一组曲线和两套主题画笔。
class _TurnedCorner extends CustomPainter {
  const _TurnedCorner(this.dark, this.radius);
  final bool dark;
  final double radius;

  // A1 折痕从上边向左量正面宽度的 18.094%，从右边向下量 14.11%。
  static const _widthFraction = .18094;
  static const _end = .1411 / _widthFraction;
  static final _crease = Path()
    ..moveTo(0, 0)
    ..quadraticBezierTo(.5 + .07 * _end, .5 * _end - .07, 1, _end);

  static final _edge = _foldedEdge();

  static Path _foldedEdge() {
    // 沿斜折痕镜像右上角，保留 14% 的余量模拟纸尖略微翘起。
    const normal = Offset(_end, -1);
    const distance = 2 * _end / (1 + _end * _end);
    final tip = const Offset(1, 0) - normal * (distance * .86);
    final right = const Offset(1, _end) - tip;
    final alongRight = right / right.distance;
    final alongLeft = tip / tip.distance;

    // 从右沿绕过折尖回到上沿。两条长弧之间留一小段圆角。
    final a = tip + alongRight * .054;
    final b = tip - alongLeft * .057;
    final bottomBend =
        tip + right * .49 + Offset(alongRight.dy, -alongRight.dx) * .043;
    final leftBend = tip * .52 + Offset(alongLeft.dy, -alongLeft.dx) * .086;
    return Path()
      ..moveTo(1, _end)
      ..quadraticBezierTo(bottomBend.dx, bottomBend.dy, a.dx, a.dy)
      ..quadraticBezierTo(tip.dx, tip.dy, b.dx, b.dy)
      ..quadraticBezierTo(leftBend.dx, leftBend.dy, 0, 0);
  }

  static final _flap = Path.from(_crease)
    ..extendWithPath(_edge, Offset.zero)
    ..close();
  static final _paper = Path()
    ..moveTo(0, 0)
    ..lineTo(1, 0)
    ..lineTo(1, _end)
    ..extendWithPath(_edge, Offset.zero)
    ..close();

  static final _light = _flapPaint(GtPalette.bookPaper, GtPalette.bookEdge);
  static final _night = _flapPaint(
    GtPalette.bookPaperDark,
    GtPalette.bookEdgeDark,
  );
  // 折角的阴影和形状按同一比例缩放，两种主题的阴影颜色也相同。
  // 只在首次使用时模糊一次。四周留出超过 3 倍模糊半径的余量，
  // 所有封面共用一张 140 × 140 的小图，拖动窗口也不会累积不同尺寸的缓存。
  static const _shadowBounds = Rect.fromLTRB(-.2, -.2, 1.2, 1.2);
  static final _shadow = _renderShadow();
  static final _shadowPixels = Rect.fromLTWH(
    0,
    0,
    _shadow.width.toDouble(),
    _shadow.height.toDouble(),
  );
  static final _shadowPaint = Paint()..filterQuality = FilterQuality.low;

  static ui.Image _renderShadow() {
    const scale = 100.0;
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(scale)
      ..translate(-_shadowBounds.left, -_shadowBounds.top)
      ..drawPath(
        _flap,
        Paint()
          ..color = GtPalette.foldShadow
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .047),
      );
    final picture = recorder.endRecording();
    try {
      final pixels = (_shadowBounds.width * scale).round();
      return picture.toImageSync(pixels, pixels);
    } finally {
      picture.dispose();
    }
  }

  // 从折痕往折尖逐渐回到侧边纸色，避免中间出现一条弧形反光。
  static Paint _flapPaint(Color paper, Color edge) {
    final shade = Color.lerp(paper, edge, .42)!;
    return Paint()
      ..shader = LinearGradient(
        begin: const Alignment(_end, _end - 2),
        end: const Alignment(-_end, _end),
        colors: [shade, shade, Color.lerp(paper, edge, .14)!, paper],
        stops: const [0, .47, .60, .92],
      ).createShader(const Rect.fromLTWH(0, 0, 1, 1));
  }

  static final _drawing = _BindingDrawing();

  @override
  void paint(Canvas canvas, Size size) =>
      _drawing.paint(canvas, size, dark, radius, _record);

  void _record(Canvas canvas, Size size) {
    final width = size.width * _widthFraction;
    final paper = dark ? GtPalette.bookPaperDark : GtPalette.bookPaper;
    final edge = dark ? GtPalette.bookEdgeDark : GtPalette.bookEdge;
    final ink = Paint()..color = paper;
    canvas.save();
    canvas.translate(size.width - width, 0);
    canvas.scale(width);
    canvas.drawPath(_paper, ink);

    // 从折角上沿沿右侧描到下圆角，白色封面也能与下层纸页分开。
    // 抵消折角的缩放，描边宽度和圆角与后面两页一致。
    final inset = _pageStroke / (2 * width);
    final r = (radius / width).clamp(inset, 1.0);
    final corner = Radius.circular(r - inset);
    final bottom = size.height / width;
    canvas.drawPath(
      Path()
        ..moveTo(0, inset)
        ..lineTo(1 - r, inset)
        ..arcToPoint(Offset(1 - inset, r), radius: corner)
        ..lineTo(1 - inset, bottom - r)
        ..arcToPoint(Offset(1 - r, bottom - inset), radius: corner),
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = _pageStroke / width
        ..color = edge,
    );

    canvas.save();
    canvas.translate(-.02, .038);
    canvas.drawImageRect(_shadow, _shadowPixels, _shadowBounds, _shadowPaint);
    canvas.restore();
    canvas.drawPath(_flap, dark ? _night : _light);
    canvas.drawPath(
      _crease,
      ink
        ..strokeWidth = .4 / width
        ..color = Color.lerp(paper, edge, .49)!,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TurnedCorner old) =>
      dark != old.dark || radius != old.radius;
}
