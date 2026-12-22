import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// 只接手从正文列表以外起步的拖动。正文里的手势仍由 Scrollable、
/// 选文和链接处理，纸面留白与正文共用同一个 ScrollPosition 和惯性。
class PaperScrollDrag extends StatelessWidget {
  const PaperScrollDrag({
    super.key,
    required this.hit,
    this.strip,
    required this.child,
  });

  final PaperDragTarget? Function(Offset global) hit;
  final StripDragTarget? Function()? strip;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    excludeFromSemantics: true,
    behavior: HitTestBehavior.translucent,
    gestures: {
      _PaperRecognizer: GestureRecognizerFactoryWithHandlers<_PaperRecognizer>(
        _PaperRecognizer.new,
        (recognizer) => recognizer.hit = hit,
      ),
      if (strip != null)
        _StripRecognizer:
            GestureRecognizerFactoryWithHandlers<_StripRecognizer>(
              _StripRecognizer.new,
              (recognizer) => recognizer.hit = strip!,
            ),
    },
    child: child,
  );
}

/// 竖排纸面已经就绪、旧画面尚未淡出时，沿用正文自己的拖动和惯性。
/// 只接收横向拖动，点击、选文等操作仍由切换层拦住。
abstract interface class StripDragTarget {
  void startDrag(DragStartDetails details);
  void updateDrag(DragUpdateDetails details);
  void endDrag(DragEndDetails details);
  void cancelDrag();
}

class _StripRecognizer extends HorizontalDragGestureRecognizer {
  _StripRecognizer()
    : super(supportedDevices: const {PointerDeviceKind.touch}) {
    onStart = (d) => _target?.startDrag(d);
    onUpdate = (d) => _target?.updateDrag(d);
    onCancel = () {
      _target?.cancelDrag();
      _target = null;
    };
    onEnd = (d) {
      _target?.endDrag(d);
      _target = null;
    };
  }

  late StripDragTarget? Function() hit;
  StripDragTarget? _target;

  @override
  bool isPointerAllowed(PointerEvent event) {
    if (_target != null || !super.isPointerAllowed(event)) return false;
    _target = hit();
    return _target != null;
  }
}

class _PaperRecognizer extends VerticalDragGestureRecognizer {
  _PaperRecognizer()
    : super(supportedDevices: const {PointerDeviceKind.touch}) {
    dragStartBehavior = DragStartBehavior.down;
    onDown = (_) => _target?.hold();
    onStart = (details) => _target?.start(details);
    onUpdate = (details) => _target?.update(details);
    onCancel = () {
      _target?.cancel();
      _target = null;
    };
    onEnd = (details) {
      _target?.end(details);
      _target = null;
    };
  }

  late PaperDragTarget? Function(Offset) hit;
  PaperDragTarget? _target;

  @override
  void handleEvent(PointerEvent event) {
    // 已识别的拖动被系统取消时也会进入 onEnd。只撤销尚未交给列表的位移，
    // 避免误当成正常松手，等画面就绪后再滚动。
    if (event is PointerCancelEvent && _target?._start != null) {
      _target?.cancel();
    }
    super.handleEvent(event);
  }

  @override
  bool isPointerAllowed(PointerEvent event) {
    if (_target != null || !super.isPointerAllowed(event)) return false;
    _target = hit(event.position);
    return _target != null;
  }
}

/// 换到滚动模式时，列表可能还在确认初始位置。此时只记手指的净位移，
/// 落位后一次性交给列表。已经抬手的旧手势不再启动延迟的惯性。
class PaperDragTarget {
  PaperDragTarget(this.position);
  final ScrollPosition? Function() position;
  ScrollHoldController? _hold;
  Drag? _drag;
  DragStartDetails? _start;
  double _pending = 0;
  bool _ended = false;

  void hold() {
    _hold = position()?.hold(() => _hold = null);
  }

  void start(DragStartDetails details) {
    _ended = false;
    _start = details;
    resume();
  }

  void resume() {
    final start = _start;
    if (start == null) return;
    final p = position();
    if (p == null) return;
    _start = null;
    _drag = p.drag(start, () => _drag = null);
    if (_pending != 0) {
      _drag?.update(
        DragUpdateDetails(
          globalPosition: start.globalPosition + Offset(0, _pending),
          delta: Offset(0, _pending),
          primaryDelta: _pending,
        ),
      );
      _pending = 0;
    }
    if (_ended) _drag?.end(DragEndDetails(primaryVelocity: 0));
  }

  void update(DragUpdateDetails details) {
    if (_start != null) {
      _pending += details.delta.dy;
    } else {
      _drag?.update(details);
    }
  }

  void end(DragEndDetails details) {
    _ended = true;
    _drag?.end(details);
  }

  void cancel() {
    _start = null;
    _pending = 0;
    _hold?.cancel();
    _drag?.cancel();
  }
}
