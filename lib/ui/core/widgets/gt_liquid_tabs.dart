import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/gt_tokens.dart';

/// 选中底块沿每个真实按钮的边界移动。书架分组不等宽，且可能带锁图标，
/// 直接用布局结果，既不用预估文字宽度，也不用跟踪滚动偏移。
class GtLiquidTabs extends StatefulWidget {
  const GtLiquidTabs({
    super.key,
    required this.index,
    required this.fill,
    required this.row,
    this.selectedLabels,
  });

  final int index;
  final Color fill;
  final Row Function(bool moving) row;
  // 仅分组需要让选中颜色下的字和锁标一起变色。裁剪层没有手势和读屏节点。
  final Row Function()? selectedLabels;

  @override
  State<GtLiquidTabs> createState() => _GtLiquidTabsState();
}

class _GtLiquidTabsState extends State<GtLiquidTabs>
    with SingleTickerProviderStateMixin {
  final _row = GlobalKey();
  late final _time = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) setState(() => _current = null);
    });
  bool _disabled = false;
  bool _jump = false;
  _Band? _current;
  late _Band _start;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disabled = MediaQuery.disableAnimationsOf(context);
    if (_disabled) _stop();
  }

  void _stop() {
    _time.stop();
    _current = null;
  }

  Rect? _bounds(int index) {
    final flex = _row.currentContext?.findRenderObject();
    if (flex is! RenderFlex ||
        !flex.hasSize ||
        index < 0 ||
        index >= flex.childCount) {
      return null;
    }
    var item = flex.firstChild!;
    for (var i = 0; i < index; i++) {
      item = flex.childAfter(item)!;
    }
    if (!item.hasSize || item.size.isEmpty) return null;
    return (item.parentData! as FlexParentData).offset & item.size;
  }

  @override
  void didUpdateWidget(GtLiquidTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    final old = _bounds(oldWidget.index);
    if (_disabled || old == null || widget.index < 0) {
      _stop();
      return;
    }
    // 连点时从当前画面接上，不跳回上一个按钮的中心。
    _start = _current ?? _Band.fromRect(old);
    _jump =
        widget.selectedLabels != null &&
        (widget.index - oldWidget.index).abs() > 1;
    _time.duration = _jump ? GtMotion.groupJump : GtMotion.tabSlide;
    _time.forward(from: 0);
  }

  Path _path(Size size) {
    final end = _bounds(widget.index);
    if (end == null) return Path();
    final target = _Band.fromRect(end);
    final reverse = _start.center > target.center;
    final start = reverse ? _start.flipped : _start;
    final dest = reverse ? target.flipped : target;
    // 前一次跨组尚未落下就改点旁边时，也要按剩余实际距离判断，
    // 避免细流提前抬起，盖住并未选中的标签。
    final stillFar =
        widget.selectedLabels != null &&
        dest.l.dx - dest.a - (start.r.dx + start.b) > 16;
    final band = _jump || stillFar
        ? start.under(dest, _time.value, size.height)
        : start.slide(dest, _time.value, widget.selectedLabels != null);
    _current = reverse ? band.flipped : band;
    return _current!.path;
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final moving = _time.isAnimating;
    final labels = widget.selectedLabels;
    final ink = moving
        ? Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: ClipPath(
                  clipper: _BandClipper(_time, _path),
                  child: ColoredBox(color: widget.fill, child: labels?.call()),
                ),
              ),
            ),
          )
        : null;
    return RepaintBoundary(
      child: Stack(
        children: [
          if (labels == null && ink != null) ink,
          KeyedSubtree(key: _row, child: widget.row(moving)),
          if (labels != null && ink != null) ink,
        ],
      ),
    );
  }
}

class _BandClipper extends CustomClipper<Path> {
  _BandClipper(Animation<double> time, this.path) : super(reclip: time);
  final Path Function(Size) path;
  @override
  Path getClip(Size size) => path(size);
  @override
  bool shouldReclip(_BandClipper old) => true;
}

double _step(double t, double a, double b) {
  final u = ((t - a) / (b - a)).clamp(0.0, 1.0);
  return u * u * (3 - 2 * u);
}

/// 两个端点分别记录位置和半径。上下边界保持连续，尾端比前端稍迟起步。
class _Band {
  const _Band(this.l, this.a, this.r, this.b);
  factory _Band.fromRect(Rect rect) {
    final radius = rect.shortestSide / 2;
    return _Band(
      Offset(rect.left + radius, rect.center.dy),
      radius,
      Offset(rect.right - radius, rect.center.dy),
      radius,
    );
  }
  final Offset l, r;
  final double a, b;
  double get center => (l.dx + r.dx) / 2;
  _Band get flipped => _Band(Offset(-r.dx, r.dy), b, Offset(-l.dx, l.dy), a);

  Path get path {
    final k = math.max(0.0, r.dx - l.dx) * .45;
    return Path()
      ..moveTo(l.dx, l.dy - a)
      ..cubicTo(l.dx + k, l.dy - a, r.dx - k, r.dy - b, r.dx, r.dy - b)
      ..arcTo(
        Rect.fromCircle(center: r, radius: b),
        -math.pi / 2,
        math.pi,
        false,
      )
      ..cubicTo(r.dx - k, r.dy + b, l.dx + k, l.dy + a, l.dx, l.dy + a)
      ..arcTo(
        Rect.fromCircle(center: l, radius: a),
        math.pi / 2,
        math.pi,
        false,
      )
      ..close();
  }

  _Band slide(_Band dest, double t, bool group) {
    final gap = dest.center - center;
    final lead = _step(t, 0, .725), follow = _step(t, group ? .185 : .137, .89);
    final rebound =
        math.sin(math.pi * _step(t, .68, 1)) * math.min(1.0, gap / 20);
    final stretch =
        math.sin(math.pi * _step(t, 0, .86)) *
        math.min(1.0, gap / 40) *
        math.min(1.0, math.min(a, b) / 13);
    return _Band(
      Offset.lerp(
        l,
        dest.l,
        follow,
      )!.translate(.75 * rebound, stretch * (group ? 2.65 : 1.53)),
      lerpDouble(a, dest.a, follow)! - stretch * (group ? 4.8 : 4.2),
      Offset.lerp(
        r,
        dest.r,
        lead,
      )!.translate(1.75 * rebound, -stretch * (group ? 1.15 : .53)),
      lerpDouble(b, dest.b, lead)! - stretch * (group ? .47 : .66),
    );
  }

  // 正式分组栏没有预览页的额外留白。细流只使用文字下方原有的几像素。
  _Band under(_Band dest, double t, double h) {
    (Offset, double) end(
      bool head,
      Offset start,
      double radius,
      Offset to,
      double target,
    ) {
      final down = _step(t, head ? 0 : .085, head ? .26 : .405);
      final across = _step(t, head ? .21 : .35, head ? .575 : .705);
      final up = _step(t, head ? .53 : .675, head ? .865 : .957);
      final kick = math.sin(math.pi * _step(t, .79, 1));
      final y = h - (head ? 2.55 : 1.5) - .35 * math.sin(2 * math.pi * across);
      final from = Offset(r.dx + (head ? b : -2), y);
      final at = Offset(dest.l.dx + (head ? 2 : -dest.a), y);
      final point = Offset.lerp(
        Offset.lerp(start, from, down),
        Offset.lerp(at, to, up),
        across,
      )!;
      final width = lerpDouble(
        lerpDouble(radius, head ? 2.05 : .8, down),
        target,
        up,
      )!;
      return (point.translate(kick * (head ? 1.65 : .8), -kick * .55), width);
    }

    final (left, rear) = end(false, l, a, dest.l, dest.a);
    final (right, front) = end(true, r, b, dest.r, dest.b);
    return _Band(left, rear, right, front);
  }
}
