import 'dart:math' as math;

enum ReaderMarginEdge { left, right, top, bottom }

enum ReaderMarginAdjustment {
  mobile(maximum: 64, step: 2),
  desktop(maximum: 128, step: 4);

  const ReaderMarginAdjustment({required this.maximum, required this.step});

  final double maximum;
  final int step;
}

typedef ReaderPageMargins = ({
  double left,
  double right,
  double top,
  double bottom,
});
double _evenMargin(num value, double maximum) =>
    ((value.clamp(0, maximum) / 2).round() * 2).toDouble();

const defaultReaderMargins = (left: 24.0, right: 24.0, top: 24.0, bottom: 24.0);
final _legacyMargins = <double, ReaderPageMargins>{24: defaultReaderMargins};

ReaderPageMargins readReaderMargins(Object? json, double legacy) {
  final horizontal = _evenMargin(legacy, 40);
  if (json is! Map) {
    return _legacyMargins.putIfAbsent(
      horizontal,
      () => (left: horizontal, right: horizontal, top: 24.0, bottom: 24.0),
    );
  }
  ReaderPageMargins read(Map data) {
    double edge(String name, double fallback) {
      final value = data[name];
      // 备份可以跨设备恢复，保存值按两端中较大的上限读取。
      return value is num && value.isFinite
          ? _evenMargin(value, ReaderMarginAdjustment.desktop.maximum)
          : fallback;
    }

    return (
      left: edge('left', horizontal),
      right: edge('right', horizontal),
      top: edge('top', 24),
      bottom: edge('bottom', 24),
    );
  }

  final single = json['single'];
  final spreadLeft = json['left'];
  if (single is Map) {
    final singleMargins = read(single);
    // 旧设置没有各组的编辑时间。单页仍是默认值时，保留自定义的双列左页。
    return singleMargins == defaultReaderMargins && spreadLeft is Map
        ? read(spreadLeft)
        : singleMargins;
  }
  return read(spreadLeft is Map ? spreadLeft : json);
}

extension ReaderMarginValues on ReaderPageMargins {
  double get horizontalOffset => (left - right) / 2;

  double valueOf(ReaderMarginEdge edge) => switch (edge) {
    ReaderMarginEdge.left => left,
    ReaderMarginEdge.right => right,
    ReaderMarginEdge.top => top,
    ReaderMarginEdge.bottom => bottom,
  };

  ReaderPageMargins limitTo(double maximum) =>
      left <= maximum && right <= maximum && top <= maximum && bottom <= maximum
      ? this
      : (
          left: math.min(left, maximum),
          right: math.min(right, maximum),
          top: math.min(top, maximum),
          bottom: math.min(bottom, maximum),
        );
  // 双列左页直接使用共用值，右页的左右留白沿书脊镜像。
  ReaderPageMargins forSpreadSide(int side) =>
      side == 0 ? this : (left: right, right: left, top: top, bottom: bottom);

  ReaderPageMargins adjust(
    ReaderMarginEdge edge,
    int steps, {
    required ReaderMarginAdjustment adjustment,
  }) {
    final current = math.min(valueOf(edge), adjustment.maximum);
    final next = _evenMargin(
      current + steps * adjustment.step,
      adjustment.maximum,
    );
    return (
      left: edge == ReaderMarginEdge.left ? next : left,
      right: edge == ReaderMarginEdge.right ? next : right,
      top: edge == ReaderMarginEdge.top ? next : top,
      bottom: edge == ReaderMarginEdge.bottom ? next : bottom,
    );
  }

  Map<String, Object?> toJson() => {
    'left': left,
    'right': right,
    'top': top,
    'bottom': bottom,
  };
}
