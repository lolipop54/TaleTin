import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';

/// 全应用共用的小号开关：只缩小外观，保留原生点击范围、拖动及无障碍语义。
class GtSwitch extends StatefulWidget {
  const GtSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.scale = 0.8,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  /// 默认沿用原外观；标题栏可进一步缩小显示，点击范围保持不变。
  final double scale;

  @override
  State<GtSwitch> createState() => _GtSwitchState();
}

class _GtSwitchState extends State<GtSwitch>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  double get _target => widget.value ? 1 : 0;
  bool _enabled = false;
  int? _pointer;
  Offset? _origin;
  bool _dragging = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = SwitchTheme.of(context);
    _enabled =
        !MediaQuery.disableAnimationsOf(context) &&
        Theme.of(context).useMaterial3 &&
        theme.trackColor != null &&
        theme.thumbColor != null;
    if (!_enabled) {
      _reset();
      _position.value = _target;
    }
  }

  @override
  void didUpdateWidget(GtSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onChanged == null) _reset();
    if (oldWidget.value != widget.value ||
        (oldWidget.onChanged != null && widget.onChanged == null)) {
      _settle();
    }
  }

  void _settle() {
    if (!_enabled || widget.onChanged == null) {
      _position.value = _target;
      return;
    }
    final distance = (_position.value - _target).abs();
    final duration = widget.value ? GtMotion.switchOn : GtMotion.switchOff;
    _position.animateTo(_target, duration: duration * math.max(.34, distance));
  }

  void _reset() {
    _pointer = null;
    _dragging = false;
  }

  // 不参加手势竞争。越过平台拖动容差后只跟随指针绘制，提交仍由原生 Switch 决定。
  void _move(PointerMoveEvent e) {
    if (_pointer != e.pointer) return;
    if (!_dragging) {
      final delta = e.localPosition - _origin!;
      final slop = computeHitSlop(
        e.kind,
        MediaQuery.gestureSettingsOf(context),
      );
      if (delta.dy.abs() > slop && delta.dy.abs() > delta.dx.abs()) {
        _reset();
      } else if (delta.dx.abs() > slop) {
        _dragging = true;
        _position.stop();
      }
      return;
    }
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    _position.value += e.localDelta.dx * direction / 20;
  }

  void _end(PointerEvent e) {
    if (_pointer != e.pointer) return;
    final dragged = _dragging;
    _reset();
    if (dragged) _settle();
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Transform.scale(
    scale: widget.scale,
    // 外观约 42×26，命中范围仍按原生开关的至少 48dp 高度计算。
    transformHitTests: false,
    child: RepaintBoundary(
      child: Listener(
        onPointerDown: (e) {
          if (_enabled &&
              widget.onChanged != null &&
              _pointer == null &&
              e.buttons == kPrimaryButton) {
            _origin = e.localPosition;
            _pointer = e.pointer;
          }
        },
        onPointerMove: _move,
        onPointerUp: _end,
        onPointerCancel: _end,
        child: CustomPaint(
          foregroundPainter: _enabled && widget.onChanged != null
              ? _SwitchFlow(
                  _position,
                  SwitchTheme.of(context),
                  Directionality.of(context),
                )
              : null,
          child: Switch(
            value: widget.value,
            onChanged: widget.onChanged,
            materialTapTargetSize: MaterialTapTargetSize.padded,
          ),
        ),
      ),
    ),
  );
}

/// 只在中间帧覆盖原生轨道。两端交还给 Switch，保留原有边线、焦点与按下反馈。
class _SwitchFlow extends CustomPainter {
  _SwitchFlow(this.position, this.theme, this.direction)
    : super(repaint: position);
  final Animation<double> position;
  final SwitchThemeData theme;
  final TextDirection direction;
  static const off = <WidgetState>{};
  static const on = {WidgetState.selected};

  @override
  void paint(Canvas canvas, Size size) {
    final u = position.value;
    if (u <= 0 || u >= 1) return;
    final track = theme.trackColor!;
    final thumb = theme.thumbColor!;
    final inactive = track.resolve(off), active = track.resolve(on);
    final left = thumb.resolve(off), right = thumb.resolve(on);
    if (inactive == null || active == null || left == null || right == null) {
      return;
    }
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    if (direction == TextDirection.rtl) canvas.scale(-1, 1);
    final capsule = RRect.fromLTRBR(
      -26,
      -16,
      26,
      16,
      const Radius.circular(16),
    );
    canvas.clipRRect(capsule);
    final ink = Paint()..color = inactive;
    canvas.drawPaint(ink);
    final border = theme.trackOutlineColor?.resolve(off);
    if (border != null) {
      final width = theme.trackOutlineWidth?.resolve(off) ?? 2;
      canvas.drawDRRect(capsule, capsule.deflate(width), ink..color = border);
    }
    // 按预览的 42 x 26 坐标绘制。圆钮比液面先走，回程则在液面退尽前合并。
    canvas.scale(52 / 42, 32 / 26);
    canvas.translate(-21, -13);
    final wave = math.sin(math.pi * u);
    final front =
        .685 * _step(u, 0, .471) +
        .315 * _step(u, 0, .865) +
        .031 * _bell((u - .705) / .065) -
        .012 * _bell((u - .796) / .056);
    final x = 42 / 52 * (16 + 20 * front);
    final y = 13 - .28 * wave;
    final edge =
        -1 +
        7.87 * _step(u, .012, .33) +
        .92 * _step(u, .33, .59) +
        37 * _step(u, .562, .977);
    final cx =
        3.65 +
        22.5 * u +
        3.3 * _step(u, .49, .68) -
        3.6 * _bell((u - .134) / .081);
    final cy = 13 - 2.1 * wave * math.cos(2 * math.pi * u - .3);
    final radius =
        (2.89 + .47 * wave + .46 * _step(u, .548, .83)) * _step(u, .09, .284);
    final stretch =
        1 + .26 * _bell((u - .307) / .084) - .081 * _bell((u - .465) / .068);
    final fan =
        1.83 * _bell((u - .246) / .074) -
        1.53 * _bell((u - .438) / .067) +
        2.35 * _bell((u - .695) / .067);
    double bank(double y) {
      final dy = (y - 13) / 13;
      return edge +
          (cy - 13) * dy * .43 +
          wave * (1.45 - 3.05 * dy * dy) +
          fan * _bell((y - cy) / 5.3);
    }

    final shore = Path()..moveTo(-2, -1);
    for (var i = -1.0; i <= 27; i++) {
      shore.lineTo(bank(i), i);
    }
    shore
      ..lineTo(-2, 27)
      ..close();
    ink.color = active;
    canvas.drawPath(shore, ink);
    if (radius > 0) {
      final rx = radius * stretch, ry = radius / stretch;
      final gap = cx - rx - bank(cy);
      // 细颈只在两条边界接近时出现，分开之后留出真实的空隙。
      final join = 1 - _step(gap, -.4, 3.3);
      if (join > 0 && gap > -rx) {
        final h = ry * join;
        final l = bank(cy) - 1, r = cx - rx * .42;
        final bridge = Path()
          ..moveTo(l - 2, cy - 2 * h)
          ..cubicTo(l + 2, cy - h * .38, r - 2, cy - h * .38, r, cy - .86 * h)
          ..lineTo(r, cy + .86 * h)
          ..cubicTo(r - 2, cy + h * .38, l + 2, cy + h * .38, l - 2, cy + 2 * h)
          ..close();
        canvas.drawPath(bridge, ink);
      }
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, cy), width: 2 * rx, height: 2 * ry),
        ink,
      );
      canvas.drawCircle(Offset(x, y), 13 * _step(u, .567, .754), ink);
    }
    final squeeze =
        1 + .091 * _bell((u - .22) / .103) - .076 * _bell((u - .419) / .078);
    final rad = 8 + 4 * _step(u, 0, .52) - wave;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(x, y),
        width: 2 * rad * 42 / 52 * squeeze,
        height: 2 * rad * 26 / 32 / squeeze,
      ),
      ink..color = Color.lerp(left, right, front)!,
    );
    canvas.restore();
  }

  double _step(double x, double a, double b) {
    final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  double _bell(double x) => math.exp(-x * x);
  @override
  bool shouldRepaint(_SwitchFlow old) =>
      old.theme != theme ||
      old.direction != direction ||
      old.position != position;
  @override
  bool? hitTest(Offset position) => false;
}
