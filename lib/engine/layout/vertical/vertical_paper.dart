import 'dart:math' as math;

/// 一页可以比视口长。末页的停止点取决于纸尾，和有没有下一章分别判断。
double stripTravel(double width, double screen, {required bool hasNext}) =>
    hasNext ? width : math.max(0, width - screen);

/// 多页标题只在末页补足原图还没显示的部分。
double stripTailWidth(double leaf, double artWidth, double preceding) =>
    math.max(leaf, artWidth - preceding);

/// 新旧章同时在场时，用视口中线上下两端所在的纸面决定系统栏颜色。
int stripPaperAtCenter(Iterable<double> ends, double distance) {
  int i = 0;
  for (final end in ends) {
    if (end > distance) return i;
    i++;
  }
  return math.max(0, i - 1);
}

/// 仅在性能验收构建记录各阶段耗时，不持有页面或书籍。
abstract final class StripTimings {
  static const enabled = bool.fromEnvironment('GT_STRIP_TIMINGS');
  static final samples = <String, List<int>>{};
  static Stopwatch? begin() => enabled ? (Stopwatch()..start()) : null;
  // 记录实际绘制（包括异常退出）的耗时，不把它当作整帧时间。
  static void measurePaint(void Function() paint) {
    if (!enabled) return paint();
    final watch = begin();
    try {
      paint();
    } finally {
      finish('paint', watch);
    }
  }

  static void finish(String stage, Stopwatch? watch) {
    if (watch == null) return;
    final values = samples[stage] ??= <int>[];
    if (values.length < 2048) values.add(watch.elapsedMicroseconds);
  }
}
