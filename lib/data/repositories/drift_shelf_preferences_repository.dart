import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/models/shelf_preferences.dart';
import '../../domain/models/shelf_sort.dart';
import '../../domain/repositories/shelf_preferences_repository.dart';
import '../database/app_database.dart';

/// 书架展示偏好存进全局 preferences。
///
/// 排序沿用旧键 `shelfSort`，布局使用新键 `shelfGridView`；老用户第一次
/// 升级时没有布局记录，仍按网格显示。
class DriftShelfPreferencesRepository implements ShelfPreferencesRepository {
  DriftShelfPreferencesRepository(this.db);
  final AppDatabase db;

  static const _sortKey = 'shelfSort';
  static const _gridKey = 'shelfGridView';

  @override
  Future<ShelfPreferences> load() async {
    final rows =
        await (db.select(db.preferences)..where(
              (t) =>
                  t.scope.equals('global') &
                  t.scopeId.equals('global') &
                  t.key.isIn([_sortKey, _gridKey]),
            ))
            .get();
    final values = {for (final row in rows) row.key: row.valueJson};
    return ShelfPreferences(
      sort: _decodeSort(values[_sortKey]),
      layout: _decodeLayout(values[_gridKey]),
    );
  }

  ShelfSort _decodeSort(String? json) {
    final name = json == null ? null : jsonDecode(json);
    return ShelfSort.values.firstWhere(
      (sort) => sort.name == name,
      orElse: () => ShelfSort.title,
    );
  }

  // 保持网格、列表原有布尔值，只有立体书架使用新标记。
  ShelfLayout _decodeLayout(String? json) =>
      switch (json == null ? null : jsonDecode(json)) {
        false => ShelfLayout.list,
        'spine' => ShelfLayout.spine,
        _ => ShelfLayout.grid,
      };

  @override
  Future<void> saveSort(ShelfSort sort) => _save(_sortKey, sort.name);

  Future<void> saveGridView(bool gridView) =>
      saveLayout(gridView ? ShelfLayout.grid : ShelfLayout.list);

  @override
  Future<void> saveLayout(ShelfLayout layout) =>
      _save(_gridKey, switch (layout) {
        ShelfLayout.grid => true,
        ShelfLayout.list => false,
        ShelfLayout.spine => 'spine',
      });

  Future<void> _save(String key, Object value) => db
      .into(db.preferences)
      .insertOnConflictUpdate(
        PreferencesCompanion.insert(
          scope: 'global',
          scopeId: 'global',
          key: key,
          valueJson: jsonEncode(value),
          updatedAt: DateTime.now().toUtc(),
        ),
      );
}
