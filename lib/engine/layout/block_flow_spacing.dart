import 'dart:math' as math;

import 'measured_block.dart';
import 'vertical_margins.dart';

/// The ordinary-flow gap also includes every empty box passed along the way.
/// Reader spacing is a floor for positive margins only.
double resolveBlockGap(
  MeasuredBlock? previous,
  MeasuredBlock current, {
  required double baseline,
  VerticalMargin? intervening,
  double? viewportExtent,
}) {
  var margin = current.leadingMargin;
  if (previous != null) margin = margin.join(previous.trailingMargin);
  if (intervening != null) margin = margin.join(intervening);
  final gap = margin.negative < 0
      ? margin.extent
      : math.max(baseline, margin.extent);
  // 旧版 MOBI 的 height 会转成段前留白，例如 44em。若连首行都放不下，
  // 把超出这一屏的空白折掉，保留可以完整呈现的正常边距和所有负边距。
  if (previous == null &&
      viewportExtent != null &&
      current.isText &&
      gap > 0 &&
      gap + current.bodyTop + current.lines.first.height > viewportExtent) {
    return 0;
  }
  return gap;
}
