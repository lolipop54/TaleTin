import 'dart:math' as math;
import 'dart:ui';

import 'measured_block.dart';

double parallelLineHeight(MeasuredBlock block, int i) =>
    block.lines[i].height +
    (i == 0 ? block.bodyTop : 0) +
    (i == block.lines.length - 1 ? block.bodyBottom : 0);

/// 图注和正文各自贴着页底换页。章首负边距仍属于第一页。
double parallelLineTop(double top, double height, double pageHeight) {
  final page = math.max(0, ((top + .01) / pageHeight).floor());
  final bottom = (page + 1) * pageHeight;
  return top + height > bottom + .1 && top > page * pageHeight + .1
      ? bottom
      : top;
}

typedef FloatFootprint = ({Rect bounds, bool right});
typedef LineInterval = ({double left, double right, double nextBottom});

/// 一行与哪些浮动外框相交，就避开哪些外框。坐标属于同一个包含块。
LineInterval floatLineInterval(
  Iterable<FloatFootprint> floats,
  double width,
  double top, {
  double height = 0,
}) {
  var left = 0.0, right = width, nextBottom = double.infinity;
  for (final item in floats) {
    final rect = item.bounds;
    if (rect.bottom <= top + .001 || rect.top >= top + math.max(.001, height)) {
      continue;
    }
    if (item.right) {
      right = math.min(right, rect.left);
    } else {
      left = math.max(left, rect.right);
    }
    nextBottom = math.min(nextBottom, rect.bottom);
  }
  return (left: left, right: right, nextBottom: nextBottom);
}
