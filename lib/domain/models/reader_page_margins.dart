enum ReaderMarginPage { single, spread }

enum ReaderMarginEdge { left, right, top, bottom }

typedef ReaderPageMargins = ({
  double left,
  double right,
  double top,
  double bottom,
});
typedef ReaderMarginProfiles = ({
  ReaderPageMargins single,
  ReaderPageMargins left,
});

double _evenMargin(num value) =>
    ((value.clamp(0, 40) / 2).round() * 2).toDouble();

const _defaultEdges = (left: 24.0, right: 24.0, top: 24.0, bottom: 24.0);
const defaultReaderMargins = (single: _defaultEdges, left: _defaultEdges);
final _legacyProfiles = <double, ReaderMarginProfiles>{
  24: defaultReaderMargins,
};

ReaderMarginProfiles readReaderMargins(Object? json, double legacy) {
  final horizontal = _evenMargin(legacy);
  if (json is! Map) {
    return _legacyProfiles.putIfAbsent(horizontal, () {
      final m = (left: horizontal, right: horizontal, top: 24.0, bottom: 24.0);
      return (single: m, left: m);
    });
  }
  ReaderPageMargins read(String page) {
    final data = json[page];
    double edge(String name, double fallback) {
      final value = data is Map ? data[name] : null;
      return value is num && value.isFinite ? _evenMargin(value) : fallback;
    }

    return (
      left: edge('left', horizontal),
      right: edge('right', horizontal),
      top: edge('top', 24),
      bottom: edge('bottom', 24),
    );
  }

  // 旧版分别保存左右页。左页是双页设置的唯一来源，恢复备份也遵循同一规则。
  return (single: read('single'), left: read('left'));
}

extension ReaderMarginValues on ReaderPageMargins {
  double get horizontalOffset => (left - right) / 2;

  double valueOf(ReaderMarginEdge edge) => switch (edge) {
    ReaderMarginEdge.left => left,
    ReaderMarginEdge.right => right,
    ReaderMarginEdge.top => top,
    ReaderMarginEdge.bottom => bottom,
  };
}

extension ReaderMarginGroups on ReaderMarginProfiles {
  ReaderPageMargins forPage(ReaderMarginPage page) =>
      page == ReaderMarginPage.single ? single : left;

  // 双页关于书脊镜像。右页只在读取时计算，无法单独写入。
  ReaderPageMargins forSpreadSide(int side) => side == 0
      ? left
      : (
          left: left.right,
          right: left.left,
          top: left.top,
          bottom: left.bottom,
        );

  ReaderMarginProfiles adjust(
    ReaderMarginPage page,
    ReaderMarginEdge edge,
    int steps,
  ) {
    final old = forPage(page);
    final next = _evenMargin(old.valueOf(edge) + steps * 2);
    final edited = (
      left: edge == ReaderMarginEdge.left ? next : old.left,
      right: edge == ReaderMarginEdge.right ? next : old.right,
      top: edge == ReaderMarginEdge.top ? next : old.top,
      bottom: edge == ReaderMarginEdge.bottom ? next : old.bottom,
    );
    return (
      single: page == ReaderMarginPage.single ? edited : single,
      left: page == ReaderMarginPage.spread ? edited : left,
    );
  }

  Map<String, Object?> toJson() => {
    for (final page in ReaderMarginPage.values)
      (page == ReaderMarginPage.single ? 'single' : 'left'): {
        for (final edge in ReaderMarginEdge.values)
          edge.name: forPage(page).valueOf(edge),
      },
  };
}
