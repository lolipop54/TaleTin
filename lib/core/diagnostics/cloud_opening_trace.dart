import 'package:flutter/foundation.dart';

/// 仅在显式开启时输出阶段、区间、时间。不要传入文件名、账号、URL 或异常正文。
abstract final class CloudOpeningTrace {
  static const enabled = bool.fromEnvironment('GT_CLOUD_TIMING');
  // 仅性能对照包指定，隔离两轮读缓存。正常构建不改变用户的缓存键。
  static const trial = enabled ? String.fromEnvironment('GT_CLOUD_TRIAL') : '';
  static const control = trial == 'serial';
  static final _clock = Stopwatch();
  static int _attempt = 0;
  static bool _shown = false;
  static void start() {
    if (!enabled) return;
    _attempt++;
    _shown = false;
    _clock
      ..reset()
      ..start();
    mark('tap');
  }

  static void mark(String phase, [int? offset, int? bytes]) {
    if (!enabled || !_clock.isRunning) return;
    debugPrintSynchronously(
      'TTCloud $_attempt ${_clock.elapsedMilliseconds} $phase'
      '${offset == null ? "" : " $offset"}${bytes == null ? "" : " $bytes"}',
    );
  }

  // 只接收内置组件生成的数值。按次记录请求开始、结束时间，能区分并发的请求。
  static int get elapsed => _clock.elapsedMilliseconds;
  static void drive(int attempt, int start, int kind, String? metrics) {
    if (!enabled ||
        !_clock.isRunning ||
        attempt != _attempt ||
        metrics == null ||
        !RegExp(r'^[0-9]{1,9}( [0-9]{1,9}){5}$').hasMatch(metrics)) {
      return;
    }
    debugPrintSynchronously('TTDrive $_attempt $start $elapsed $kind $metrics');
  }

  static int get attempt => _attempt;

  static void presented() {
    if (!enabled || _shown) return;
    _shown = true;
    mark('presented');
  }

  static void end() {
    if (!enabled) return;
    mark('closed');
    _clock.stop();
  }
}
