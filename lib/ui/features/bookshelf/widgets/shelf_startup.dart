import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/theme/gt_tokens.dart';

/// 只属于启动时的那一屏书。先按原流程构建、解码封面，首页放行时才开始计时。
class ShelfStartup {
  ShelfStartup(TickerProvider vsync, {required bool windows})
    : spread = windows
          ? GtMotion.windowsShelfStartSpread
          : GtMotion.shelfStartSpread,
      _clock = AnimationController(vsync: vsync);

  final Duration spread;
  final AnimationController _clock;
  Animation<double> get entrance => _clock.view;
  ScrollController? _scroll;
  int _count = 0;
  bool _scheduled = false;
  bool _disposed = false;

  ValueNotifier<bool>? _moving;
  double? _heldMs;
  double _opacityAtRelease = 0;

  bool get finished => _moving == null && _clock.isCompleted;

  /// 取已有布局的可见范围，不遍历书库，也不让预取区分摊首屏时间。
  void layout(ScrollController scroll, int count) {
    if (finished) return;
    if ((_clock.isAnimating || _heldMs != null) && _count != count) {
      finish();
      return;
    }
    if (_heldMs != null) return;
    _count = count;
    if (_scroll != scroll) {
      _scroll?.removeListener(_follow);
      _scroll = scroll..addListener(_follow);
    }
  }

  void start() {
    if (_scheduled || finished) return;
    _scheduled = true;
    // MainShell 在同一帧末尾放行首帧。不能在系统启动画面后面提前播完。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || finished) return;
      if (_count == 0 || _scroll?.hasClients != true || _scroll!.offset != 0) {
        finish();
        return;
      }
      _clock.duration =
          GtMotion.shelfBookRise + (_count == 1 ? Duration.zero : spread);
      _clock.forward().then((_) => _stopListening());
    });
  }

  void _stopListening() {
    _scroll?.removeListener(_follow);
    _scroll = null;
    _moving?.removeListener(_settle);
    _moving = null;
  }

  // 滚动时固定每本书已画出的上移量，列表直接使用原手势的位移。
  // 未显现的书从正常位置淡入，避免一帧内整屏突然出现或继续等逐本延时。
  void _follow() {
    final position = _scroll!.position;
    if (finished ||
        !_clock.isAnimating ||
        !position.isScrollingNotifier.value) {
      finish();
      return;
    }
    _heldMs = (_clock.lastElapsedDuration?.inMicroseconds ?? 0) / 1000;
    _stopListening();
    _moving = position.isScrollingNotifier..addListener(_settle);
    _clock.duration = const Duration(milliseconds: 90);
    _clock.forward(from: 0);
  }

  void _settle() {
    if (_moving!.value) return;
    _opacityAtRelease = _clock.value;
    _stopListening();
    _clock.duration = const Duration(milliseconds: 160);
    _clock.forward(from: 0);
  }

  // 页面被遮住或内容切换时直接落位。
  void finish() {
    if (finished) return;
    _stopListening();
    _clock.value = 1;
  }

  void dispose() {
    _disposed = true;
    _stopListening();
    _clock.dispose();
  }

  Widget tile(int index, Widget child) {
    if (finished || index >= _count) return child;
    final u = _count <= 1 ? 0.0 : index / (_count - 1);
    final delay = (spread.inMilliseconds * u).round();
    return ShelfStartupTile(startup: this, delay: delay, child: child);
  }
}

/// 动画在书籍的重绘边界外合成，整个过程不重新构建和排版封面、标题及作者。
class ShelfStartupTile extends SingleChildRenderObjectWidget {
  const ShelfStartupTile({
    super.key,
    required this.startup,
    required this.delay,
    required super.child,
  });

  final ShelfStartup startup;
  AnimationController get clock => startup._clock;
  final int delay;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _StartupPaint(startup, delay);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _StartupPaint).delay = delay;
  }
}

class _StartupPaint extends RenderProxyBox {
  _StartupPaint(this.startup, this._delay);

  final ShelfStartup startup;
  AnimationController get clock => startup._clock;
  int _delay;
  set delay(int value) {
    if (value == _delay) return;
    _delay = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (!startup.finished) clock.addListener(_tick);
  }

  @override
  void detach() {
    clock.removeListener(_tick);
    super.detach();
  }

  void _tick() {
    if (startup.finished) clock.removeListener(_tick);
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (startup.finished) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final held = startup._heldMs;
    final ms =
        (held ?? (clock.lastElapsedDuration?.inMicroseconds ?? 0) / 1000) -
        _delay;
    if (ms <= 0 && held == null) {
      // 首帧仍被系统启动画面遮挡时，先录好封面和文字的绘制指令。
      // 透明层保证放行前后的任何一帧都不会闪出未入场的书。
      if (!clock.isAnimating) {
        layer = context.pushOpacity(
          offset,
          0,
          super.paint,
          oldLayer: layer as OpacityLayer?,
        );
      } else {
        layer = null;
      }
      return;
    }

    // 让封面先显清。上移速度在全程的 1/3（120ms）达到最高，此时已接近九成不透明。
    final p = (ms / GtMotion.shelfBookRise.inMilliseconds).clamp(0.0, 1.0);
    final t = 1 - p;
    var dy = GtSize.shelfEntryOffset * (1 + 3 * p) * t * t * t;
    var reveal = 0.0;
    if (held != null) {
      if (ms <= 0) dy = 0;
      if (startup._moving != null) {
        reveal = clock.value;
      } else {
        final progress = Curves.easeOut.transform(clock.value);
        dy *= 1 - progress;
        final from = startup._opacityAtRelease;
        reveal = from + (1 - from) * progress;
      }
    }
    final position = offset.translate(0, dy);
    if (reveal == 1 || ms >= GtMotion.shelfBookFade.inMilliseconds) {
      layer = null;
      super.paint(context, position);
      return;
    }
    final a = (ms < 0 ? 0.0 : ms) / GtMotion.shelfBookFade.inMilliseconds;
    final r = 1 - a;
    final alpha = (255 * (1 - (1 - reveal) * (1 + a) * r * r * r)).round();
    layer = context.pushOpacity(
      position,
      alpha,
      super.paint,
      oldLayer: layer as OpacityLayer?,
    );
  }
}
