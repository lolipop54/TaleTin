import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// 「叠浪」只改变滑块轮廓。圆心由 Slider 绘制时传入，不插值也不接管手势。
class SettingsSliderWave {
  SettingsSliderWave(this._vsync);

  final TickerProvider _vsync;
  Ticker? _ticker;
  RenderBox? _slider;
  Duration _last = Duration.zero;
  double _travel = 0;
  double _pending = 0;
  double _speed = 0;
  double _idle = 0;
  bool _held = false;
  double _tapValue = 0, _tapScale = 0, _tapLimit = 0;

  // 有符号的拖尾方向、无符号的拉伸幅度、急转时横穿滑块的涌动。
  double _lag = 0, _lagSpeed = 0;
  double _stretch = 0, _stretchSpeed = 0;
  double _surge = 0, _surgeSpeed = 0;
  double _flow = 0, _phase = 0;

  /// 只累计 Slider 接受的位移。触点越过端点、同一帧多次上报都不会额外造浪。
  void drag(double fractionDelta) {
    final distance = fractionDelta * _travel;
    if (distance == 0) return;
    _held = true;
    _pending += distance;
    _startTicker();
  }

  // 点击时沿用位置动画的帧和时钟。连续点击从屏幕上的位置接着走，保留已有的波形。
  void beginTap(double from, double target, double range) {
    _tapScale = _travel / range;
    final distance = ((target - from) * _tapScale).abs();
    if (distance == 0) {
      endTap();
      return;
    }
    _ticker?.stop();
    _last = Duration.zero;
    _pending = 0;
    _tapValue = from;
    // 按滑块直径计算行程，给短途和长途不同的形变上限。
    _tapLimit = 4 + 15 * (1 - math.exp(-distance / 3.5));
  }

  void updateTap(double value, Duration? elapsed) {
    if (_tapLimit == 0) return;
    if (elapsed == null) {
      endTap();
      return;
    }
    final us = (elapsed - _last).inMicroseconds;
    if (us <= 0) return;
    _last = elapsed;
    final speed = (value - _tapValue) * _tapScale * 1e6 / us;
    _tapValue = value;
    // 点击缓出的前几帧很快，平滑压缩速度，避免中长距离都拉到最大。
    _advance(
      (us / 1e6).clamp(.001, .08),
      _tapLimit * speed / (17 + speed.abs()),
    );
  }

  // 位置动画结束或被其他操作接管，之后只需重绘轮廓。
  void endTap() {
    if (_tapLimit == 0) return;
    _tapLimit = 0;
    _startTicker();
  }

  void _startTicker() {
    final ticker = _ticker ??= _vsync.createTicker(_tick);
    if (!ticker.isActive) {
      _last = Duration.zero;
      ticker.start();
    }
  }

  void release() => _held = false;

  void reset() {
    _ticker?.stop();
    _tapLimit = 0;
    _held = false;
    _pending = _idle = _speed = _flow = _phase = 0;
    _lag = _lagSpeed = _stretch = _stretchSpeed = _surge = _surgeSpeed = 0;
  }

  void dispose() {
    _ticker?.dispose();
    _slider = null;
  }

  void _tick(Duration elapsed) {
    final elapsedUs = (elapsed - _last).inMicroseconds;
    _last = elapsed;
    final dt = elapsedUs == 0 ? 1 / 60 : (elapsedUs / 1e6).clamp(.001, .08);
    _advance(dt, _pending == 0 ? null : (_pending / dt).clamp(-30.0, 30.0));
    _pending = 0;
    if (_speed == 0 &&
        _lag.abs() +
                _stretch.abs() +
                _surge.abs() +
                _flow.abs() +
                .04 *
                    (_lagSpeed.abs() +
                        _stretchSpeed.abs() +
                        _surgeSpeed.abs()) <
            .0015) {
      reset();
    }
    // SliderComponentShape 没有 repaint 参数。只刷新上次实际画滑块的
    // RenderBox，回弹时不用重建面板、重新测量数字或触发数值回调。
    final slider = _slider;
    if (slider != null && slider.attached) slider.markNeedsPaint();
  }

  void _advance(double dt, double? instant) {
    if (instant != null) {
      _speed += (instant - _speed) * (1 - math.exp(-dt / .032));
      _idle = 0;
    }
    // 大帧拆成至多 5ms 的小步，低帧率下弹性回落也稳定。
    final steps = (dt * 200).ceil();
    for (var i = 0; i < steps; i++) {
      _step(dt / steps);
    }
  }

  void _step(double dt) {
    _idle += dt;
    if (_tapLimit == 0 && (!_held || _idle > .033)) {
      _speed *= math.exp(-dt / (_held ? .031 : .017));
      if (_speed.abs() < .009) _speed = 0;
    }
    // tanh 平滑限制快甩时的最大形变，反向时从当前波形连续过渡。
    final drive = 2 / (1 + math.exp(-2 * _speed / 8.4)) - 1;
    _lagSpeed += ((drive - _lag) * 576 - 29.52 * _lagSpeed) * dt;
    _lag += _lagSpeed * dt;
    _stretchSpeed +=
        ((drive.abs() - _stretch) * 576 - 29.76 * _stretchSpeed) * dt;
    _stretch += _stretchSpeed * dt;
    final force = ((drive - _lag) * .92 + _lagSpeed * .014).clamp(-1.0, 1.0);
    _surgeSpeed += ((force - _surge) * 600 - 19 * _surgeSpeed) * dt;
    _surge += _surgeSpeed * dt;
    _flow += (drive - _flow) * (1 - math.exp(-dt / .077));
    _phase += dt * (15 * _flow + 1.7 * _lag);
  }

  // 圆周方向只算一次，坐标数组等到第一次实际拖动时才分配。
  static const _count = 96;
  static final _cos = List<double>.generate(
    _count,
    (i) => math.cos(i * 2 * math.pi / _count),
  );
  static final _sin = List<double>.generate(
    _count,
    (i) => math.sin(i * 2 * math.pi / _count),
  );
  late final _x = Float64List(_count);
  late final _y = Float64List(_count);

  /// 静止时返回 null，让原来的圆形、阴影与数字绘制保持不变。
  Path? outline({
    required RenderBox slider,
    required Offset center,
    required double value,
    required TextDirection direction,
    required double radius,
    required double trackHeight,
  }) {
    _slider = slider;
    final travel = math.max(0.0, slider.size.width - 2 * radius);
    final rtl = direction == TextDirection.rtl;
    _travel = (rtl ? -travel : travel) / (2 * radius);
    if (_lag == 0 && _stretch == 0 && _surge == 0) return null;

    final lag = _lag.clamp(-1.05, 1.05);
    final stretch = _stretch.clamp(-.19, 1.04);
    final surge = _surge.clamp(-.63, .63);
    final energy = math.min(
      1.0,
      stretch.abs() * .76 + lag.abs() * .31 + surge.abs() * .95,
    );
    final phase = _phase + .33 * math.cos(_phase * .61);
    final waist = math.min(1.0, trackHeight / (2 * radius)) + .028;
    double left = 0, right = 0, top = 0;
    for (var i = 0; i < _count; i++) {
      final c = _cos[i], s = _sin[i];
      final back = (.5 - .5 * c * lag).clamp(0.0, 1.0);
      // 上、下缘的两道波错开，前端圆润，后端随速度拉长。
      final roll =
          ((.075 + .083 * back) * math.sin(6.5 * c + phase + 1.47 * s) +
              .041 * math.cos(3.6 * c + .66 * _phase - 1.83 * s)) *
          (.26 + .74 * s * s) *
          (.56 + .86 * back);
      final lift =
          .122 * back * lag * math.sin(.8 * _phase + 1.2 * c) +
          .092 * surge * c;
      final wave = energy * roll + .065 * surge * c * (4 * c * c - 3);
      final x =
          c * (1 + .323 * stretch + wave) -
          .278 * lag * c * c +
          .018 * surge * s * s;
      var y =
          s * (1 - .54 * .323 * stretch + wave + .028 * back * stretch) + lift;
      // 中心留出数字和进度段交界的位置，避免波谷切进滑块中央。
      final gap = waist - y.abs();
      y += s * .5 * (gap + math.sqrt(gap * gap + .0016)) * math.exp(-8 * x * x);
      _x[i] = x * radius;
      _y[i] = y * radius;
      left = math.max(left, -_x[i]);
      right = math.max(right, _x[i]);
      top = math.max(top, _y[i].abs());
    }

    // 只收住越界的那一侧。圆心沿用 Flutter 传入的绘制坐标，不能把它
    // 当成从轨道左端算起的局部坐标。
    final localX = radius + travel * (rtl ? 1 - value : value);
    final scaleLeft = math.min(1.0, localX / left);
    final scaleRight = math.min(1.0, (slider.size.width - localX) / right);
    final scaleY = math.min(1.0, (slider.size.height / 2 - .65) / top);
    for (var i = 0; i < _count; i++) {
      _x[i] = center.dx + _x[i] * (_x[i] < 0 ? scaleLeft : scaleRight);
      _y[i] = center.dy + _y[i] * scaleY;
    }
    final path = Path()
      ..moveTo((_x.last + _x.first) / 2, (_y.last + _y.first) / 2);
    for (var i = 0; i < _count; i++) {
      final next = (i + 1) % _count;
      path.quadraticBezierTo(
        _x[i],
        _y[i],
        (_x[i] + _x[next]) / 2,
        (_y[i] + _y[next]) / 2,
      );
    }
    return path..close();
  }
}
