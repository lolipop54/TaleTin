import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 仅由当前阅读会话持有，切换到分页再回来仍使用原来的滚动倍率。
class PictureScrollViewport {
  static double limit(double value) {
    final scale = value.clamp(.25, 8.0);
    return (scale - 1).abs() < .000001 ? 1 : scale;
  }

  double scale = 1;
  // 水平位置按视口宽度保存，窗口缩放后仍显示同一部分。
  double left = 0;
}

/// 分页变换当前页，连续滚动则由列表按新宽度接续相邻图片。
class PictureZoom extends StatefulWidget {
  const PictureZoom({
    super.key,
    required this.child,
    required this.cancelMotion,
    this.detail,
    this.onZoom,
    this.scrollViewport,
    this.onScrollZoom,
    this.onPinch,
    this.onImageHold,
  });
  final Widget child;
  final VoidCallback cancelMotion;
  final Widget Function(double)? detail;
  final ValueChanged<bool>? onZoom;
  final PictureScrollViewport? scrollViewport;
  final void Function(double scale, Offset from, Offset to)? onScrollZoom;
  final ValueChanged<bool>? onPinch;
  final ValueChanged<Offset>? onImageHold;
  @override
  State<PictureZoom> createState() => _PictureZoomState();
}

class _PictureZoomState extends State<PictureZoom> {
  double _pageScale = 1;
  double get _scale => widget.scrollViewport?.scale ?? _pageScale;
  bool get _scrolling => widget.scrollViewport != null;
  Offset _offset = Offset.zero;
  final _points = <int, Offset>{};
  bool _pinching = false;
  void _adjust(Offset focus, double scale, {Offset movement = Offset.zero}) {
    if (_scrolling) {
      widget.onScrollZoom!(
        PictureScrollViewport.limit(scale),
        focus,
        focus + movement,
      );
      return;
    }
    final size = context.size!;
    scale = scale.clamp(1, 8);
    final offset = focus - (focus - _offset) * (scale / _scale) + movement;
    final changed = (_scale > 1) != (scale > 1);
    setState(() {
      _pageScale = scale;
      _offset = Offset(
        offset.dx.clamp(size.width * (1 - scale), 0),
        offset.dy.clamp(size.height * (1 - scale), 0),
      );
    });
    if (changed) widget.onZoom?.call(scale > 1);
  }

  void _end(PointerEvent e) {
    _points.remove(e.pointer);
    if (_points.isEmpty && _pinching) {
      _pinching = false;
      widget.onPinch?.call(false);
    }
  }

  void _move(PointerMoveEvent e) {
    if (!_points.containsKey(e.pointer)) return;
    final previous = _points[e.pointer]!;
    _points[e.pointer] = e.localPosition;
    if (_points.length == 2) {
      final other = _points.entries.firstWhere((p) => p.key != e.pointer).value;
      final old = (previous - other).distance;
      if (old < 1) return;
      _adjust(
        (previous + other) / 2,
        _scale * (e.localPosition - other).distance / old,
        movement: (e.localPosition - previous) / 2,
      );
    } else if (_scrolling && _pinching && _points.length == 1) {
      _adjust(previous, _scale, movement: e.localPosition - previous);
    } else if (!_scrolling && _scale > 1 && !_pinching) {
      _adjust(e.localPosition, _scale, movement: e.localPosition - previous);
    }
  }

  void _wheel(PointerSignalEvent e) {
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    if (e is! PointerScrollEvent ||
        e.scrollDelta.dy == 0 ||
        !ctrl && _scale == 1) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      if (!mounted) return;
      if (ctrl) {
        widget.cancelMotion();
        _adjust(e.localPosition, _scale * (e.scrollDelta.dy < 0 ? 1.25 : .8));
      } else {
        _adjust(e.localPosition, _scale, movement: -e.scrollDelta);
      }
    });
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (e) {
      _points[e.pointer] = e.localPosition;
      if (_points.length == 2) {
        _pinching = true;
        widget.onPinch?.call(true);
        widget.cancelMotion();
      }
    },
    onPointerUp: _end,
    onPointerCancel: _end,
    onPointerMove: _move,
    onPointerSignal: _scrolling ? null : _wheel,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart:
          (!_scrolling && _scale != 1) || widget.onImageHold == null
          ? null
          : (e) {
              if (!_pinching && _points.length == 1) {
                widget.onImageHold?.call(e.localPosition);
              }
            },
      // 漫画正文所有区域均不注册双击。单击可以在抬手时直接交给翻页或菜单。
      onPanStart: !_scrolling && _scale > 1 ? (_) {} : null,
      onHorizontalDragUpdate: _scrolling && _scale > 1
          ? (e) {
              if (!_pinching) {
                _adjust(e.localPosition, _scale, movement: e.delta);
              }
            }
          : null,
      child: _scrolling
          ? widget.child
          : ClipRect(
              child: Transform(
                transform: Matrix4.identity()
                  ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
                  ..scaleByDouble(_scale, _scale, 1, 1),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    IgnorePointer(ignoring: _scale > 1, child: widget.child),
                    if (_scale > 1 && widget.detail != null)
                      IgnorePointer(
                        child: widget.detail!(_scale.ceilToDouble()),
                      ),
                  ],
                ),
              ),
            ),
    ),
  );
}
