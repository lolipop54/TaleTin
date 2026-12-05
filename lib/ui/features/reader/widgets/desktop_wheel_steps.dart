import 'reader_turn_timing.dart';

/// 分页把同方向的细小滚轮信号合成一格。普通一格立即通过，大位移不跳页。
class DesktopWheelSteps {
  DesktopWheelSteps(this.readStepPixels);

  final int? Function() readStepPixels;
  Duration? _previous;
  int? _stepPixels;
  double _remainder = 0;

  bool? add({
    required double delta,
    required Duration timeStamp,
    required double pixelRatio,
  }) {
    final previous = _previous;
    if (previous == null || timeStamp - previous >= readerRapidTurnInterval) {
      _stepPixels = readStepPixels();
      _remainder = 0;
    }
    _previous = timeStamp;
    final step = _stepPixels;
    if (step == null) return delta > 0;
    final ticks = delta * pixelRatio / step;
    const epsilon = 0.000001;
    if (ticks.abs() >= 1 - epsilon) {
      _remainder = 0;
      return ticks > 0;
    }
    if (_remainder.sign != ticks.sign) _remainder = 0;
    _remainder += ticks;
    if (_remainder.abs() < 1 - epsilon) return null;
    _remainder -= ticks.sign;
    if (_remainder.abs() < epsilon) _remainder = 0;
    return ticks > 0;
  }

  void reset() {
    _previous = null;
    _remainder = 0;
  }
}
