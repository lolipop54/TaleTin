part of 'table_layout.dart';

/// 横竖排共用原书行组和相邻行避断声明，具体能否放下由分页方向决定。
({int headerRows, Map<int, int> keptGroups, Set<int> forcedRows})
tableBreakRules(
  DisplayTableGrid display,
  StyleTable styles,
  List<ComputedStyle> rowStyles,
) {
  bool avoidsPage(String? value) => value == 'avoid' || value == 'avoid-page';
  final keptGroups = <int, int>{};
  var headerRows = 0;
  for (var i = 0; i < display.rows.length;) {
    final first = i;
    final parent = display.rows[i++].parent;
    while (i < display.rows.length && display.rows[i].parent == parent) {
      i++;
    }
    if (parent == null || parent == display.element) continue;
    final group = styles[parent.element.styleId ?? 0].block;
    // 已入库的样式保存作者声明。thead 的默认避断也适用于这些书。
    final avoid =
        group.breakInside ??
        TagDefaults.forTag(parent.element.tag)?['break-inside'];
    if (first == 0 &&
        parent.display == DisplaySpec.tableHeaderGroup &&
        avoidsPage(avoid)) {
      headerRows = i;
    }
    if (avoidsPage(avoid)) keptGroups[first] = i;
  }
  if (headerRows > 0) {
    for (var r = headerRows; r < rowStyles.length; r++) {
      final avoid = rowStyles[r].block.breakInside;
      if (avoidsPage(avoid)) {
        keptGroups.putIfAbsent(r, () => r + 1);
      }
    }
  }
  // 相邻行的两个声明约束的是同一个断点。与已有的行组范围有交集时，
  // 组首也要预留连接的行；仅仅首尾相接的两个独立行组仍可在组间分页。
  var firstKept = -1;
  const forced = {'page', 'left', 'right', 'recto', 'verso'};
  for (var i = 0; i < rowStyles.length; i++) {
    final after = rowStyles[i].block.breakAfter;
    if (i + 1 < rowStyles.length) {
      final before = rowStyles[i + 1].block.breakBefore;
      if (!forced.contains(after) &&
          !forced.contains(before) &&
          (avoidsPage(after) || avoidsPage(before))) {
        keptGroups[i] = math.max(keptGroups[i] ?? 0, i + 2);
      }
    }
    final end = keptGroups[i];
    if (end == null) continue;
    if (i < (keptGroups[firstKept] ?? 0)) {
      keptGroups[firstKept] = math.max(keptGroups[firstKept]!, end);
    } else {
      firstKept = i;
    }
  }
  return (
    headerRows: headerRows,
    keptGroups: keptGroups,
    forcedRows: {
      for (var r = 1; r < rowStyles.length; r++)
        if (forced.contains(rowStyles[r - 1].block.breakAfter) ||
            forced.contains(rowStyles[r].block.breakBefore))
          r,
    },
  );
}
