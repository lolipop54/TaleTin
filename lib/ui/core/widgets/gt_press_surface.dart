import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';
import 'gt_button_tap_area.dart';

/// 只监听触点，手势、键盘、焦点、点击和长按仍由外面的 Forui 按钮处理。
class GtPressSurface extends StatefulWidget {
  const GtPressSurface({
    super.key,
    required this.decoration,
    required this.child,
    this.minimumSize,
    this.enabled = true,
  });

  final Decoration decoration;
  final Size? minimumSize;
  final bool enabled;
  final Widget child;

  @override
  State<GtPressSurface> createState() => _GtPressSurfaceState();
}

class _GtPressSurfaceState extends State<GtPressSurface>
    with SingleTickerProviderStateMixin {
  late final _pressure = AnimationController.unbounded(vsync: this);
  int? _pointer;
  bool _capsule = false;
  Offset _touch = const Offset(.5, .5);
  final _edge = _OutlineSamples();

  ShapeDecoration? get _shape => switch (widget.decoration) {
    ShapeDecoration base => base,
    BoxDecoration base => ShapeDecoration.fromBoxDecoration(base),
    _ => null,
  };

  // 只让有底色或描边的横向胶囊整体回弹。弹窗使用大圆角 BoxDecoration，
  // 常规按钮使用 StadiumBorder，方形图标按钮仍按原来的圆钮处理。
  bool _isCapsule(Size size) {
    final skin = _shape;
    if (size.width <= size.height || skin == null) return false;
    final shape = skin.shape;
    if (shape is! OutlinedBorder) return false;
    if ((skin.color?.a ?? 0) == 0 && shape.side.style == BorderStyle.none) {
      return false;
    }
    return switch (shape) {
      StadiumBorder() => true,
      RoundedRectangleBorder(:final borderRadius) =>
        borderRadius
            .resolve(Directionality.of(context))
            .toRRect(Offset.zero & size)
            .isStadium,
      _ => false,
    };
  }

  @override
  void dispose() {
    _pressure.dispose();
    super.dispose();
  }

  void _locate(PointerEvent e) {
    final box = context.size!;
    if (box.isEmpty) return;
    _touch = Offset(
      (e.localPosition.dx / box.width).clamp(0, 1),
      (e.localPosition.dy / box.height).clamp(0, 1),
    );
  }

  void _start(PointerDownEvent e) {
    if (_pointer != null || e.buttons != kPrimaryButton) return;
    _pointer = e.pointer;
    _capsule = _isCapsule(context.size!);
    if (!_capsule) _locate(e);
    // 快速点按也让按压完整出现，回调不等待动效。
    _pressure
        .animateTo(1, duration: GtMotion.pressDown, curve: Curves.easeOutCubic)
        .then((_) {
          if (_pointer == null) _release();
        });
  }

  void _release() {
    _pressure.animateTo(
      0,
      duration: _capsule ? GtMotion.capsuleReturn : GtMotion.pressReturn,
      curve: _capsule ? const _CapsuleSpring() : Curves.easeOutBack,
    );
  }

  void _end(PointerEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    if (!_pressure.isAnimating || e is PointerCancelEvent) _release();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && !MediaQuery.disableAnimationsOf(context);
    if (!active) {
      _pointer = null;
      if (_pressure.isAnimating || _pressure.value != 0) _pressure.value = 0;
    }
    return Listener(
      onPointerDown: active ? _start : null,
      onPointerMove: (e) {
        if (!_capsule && e.pointer == _pointer) setState(() => _locate(e));
      },
      onPointerCancel: _end,
      onPointerUp: _end,
      child: AnimatedBuilder(
        animation: _pressure,
        child: widget.child,
        builder: (_, child) {
          final p = active && (_pointer != null || _pressure.isAnimating)
              ? _pressure.value
              : 0.0;
          final shape = p == 0 ? null : _shape;
          final amount = _capsule ? p : 0.0;
          final scale = 1 - .026 * amount;
          final surface = DecoratedBox(
            decoration: shape == null
                ? widget.decoration
                : ShapeDecoration(
                    color: shape.color,
                    shape: _PressedBorder(
                      shape.shape,
                      _edge,
                      _touch,
                      p,
                      _capsule,
                    ),
                  ),
            // 保持子树和点击区域不变。文字轻微跟随，不按底色的比例压扁。
            child: Transform(
              alignment: Alignment.center,
              transformHitTests: false,
              transform: Matrix4.diagonal3Values(scale, scale, 1)
                ..setTranslationRaw(0, _capsuleDrop * amount, 0),
              child: child,
            ),
          );
          final minimum = widget.minimumSize;
          return minimum == null
              ? surface
              : GtButtonTapArea(minimumSize: minimum, child: surface);
        },
      ),
    );
  }
}

const _capsuleDrop = 1.05;

/// 按预览的阻尼和频率回弹。约 101ms 时略高于原形，随后振幅逐渐减小。
class _CapsuleSpring extends Curve {
  const _CapsuleSpring();

  @override
  double transformInternal(double t) {
    final seconds = t * GtMotion.capsuleReturn.inMilliseconds / 1000;
    final phase = 31 * seconds;
    return 1 -
        math.exp(-11.4 * seconds) *
            (math.cos(phase) + 11.4 / 31 * math.sin(phase));
  }
}

/// 从当前的圆形、胶囊或圆角矩形取点。图形不变时复用采样，避免逐帧测路径。
class _OutlineSamples {
  (Size, ShapeBorder, TextDirection?)? _key;
  late List<Offset> _points;
  List<Offset> points(Size size, ShapeBorder shape, TextDirection? direction) {
    final key = (size, shape, direction);
    if (_key != key) {
      final path = shape.getOuterPath(
        Offset.zero & size,
        textDirection: direction,
      );
      final metric = path.computeMetrics().firstOrNull;
      if (metric == null) return const [];
      final count = (metric.length / 2).ceil().clamp(64, 240);
      _points = List.generate(
        count,
        (i) => metric.getTangentForOffset(metric.length * i / count)!.position,
      );
      _key = key;
    }
    return _points;
  }
}

class _PressedBorder extends ShapeBorder {
  const _PressedBorder(
    this.original,
    this.edge,
    this.touch,
    this.pressure,
    this.capsule,
  );
  final ShapeBorder original;
  final _OutlineSamples edge;
  final Offset touch;
  final double pressure;
  final bool capsule;

  @override
  EdgeInsetsGeometry get dimensions => original.dimensions;
  @override
  ShapeBorder scale(double t) =>
      _PressedBorder(original.scale(t), edge, touch, pressure, capsule);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    if (rect.isEmpty) return Path();
    if (capsule) {
      // 上下边保持平直，两端按新高度画半圆。每端最多伸展 5dp，
      // 让整行长按钮和并排的短按钮都不挤到旁边的操作。
      final height = rect.height * (1 - .154 * pressure);
      final spread = math.min(rect.width * .029, 5.0) * pressure;
      final bounds = Rect.fromCenter(
        center: rect.center.translate(0, _capsuleDrop * pressure),
        width: rect.width + 2 * spread,
        height: height,
      );
      return Path()..addRRect(
        RRect.fromRectAndRadius(bounds, Radius.circular(height / 2)),
      );
    }
    final a = rect.width / 2, r = rect.height / 2;
    final circle = a < r * 1.3;
    final p = pressure * (circle ? .69 : 1);
    final dx = touch.dx * 2 - 1;
    final face = (.8 - (touch.dy * 2 - 1) * 1.98).clamp(-1.0, 1.0);
    final local = dx * (a - r * .28);
    final path = Path();
    var first = true;
    for (final point in edge.points(rect.size, original, textDirection)) {
      final x = point.dx - a, y = point.dy - r, q = x / a;
      final distance = (x - local) / (1.08 * r);
      final zone = math.exp(-distance * distance);
      // 受力一面局部内凹，另一面略微鼓起，避免把中间夹成对称的细腰。
      final squash = circle
          ? .165 + .065 * zone
          : .074 + .125 * zone + .075 * dx * q;
      final bend = circle
          ? .09 * face
          : face * (.285 * zone + .04) - .046 * q + .022 * dx;
      final px =
          rect.left +
          point.dx +
          r * p * (q * (.156 - .10 * dx * q) - .072 * dx);
      final py = rect.top + point.dy + p * (r * bend - y * squash);
      if (first) {
        path.moveTo(px, py);
        first = false;
      } else {
        path.lineTo(px, py);
      }
    }
    return path..close();
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (original case OutlinedBorder(:final side)
        when side.style == BorderStyle.solid) {
      canvas.drawPath(
        getOuterPath(rect, textDirection: textDirection),
        side.toPaint(),
      );
    }
  }
}
