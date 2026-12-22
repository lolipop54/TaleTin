import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/services/local_book_files.dart';
import '../database/app_database.dart';

/// 每种导入用途只写自己的一行。目录路径、搜索词和勾选项仍只属于本次选文件。
class DriftLocalFilesModeRepository implements LocalFilesModeRepository {
  DriftLocalFilesModeRepository(this._db);
  final AppDatabase _db;

  String _key(LocalFilePurpose purpose) => 'localFilesMode.${purpose.name}';

  @override
  Future<Map<LocalFilePurpose, LocalFilesMode>> load() async {
    final keys = {for (final p in LocalFilePurpose.values) _key(p): p};
    final rows =
        await (_db.select(_db.preferences)..where(
              (t) =>
                  t.scope.equals('global') &
                  t.scopeId.equals('global') &
                  t.key.isIn(keys.keys),
            ))
            .get();
    return {
      for (final row in rows)
        keys[row.key]!: row.valueJson == jsonEncode(LocalFilesMode.folders.name)
            ? LocalFilesMode.folders
            : LocalFilesMode.smart,
    };
  }

  @override
  Future<void> save(LocalFilePurpose purpose, LocalFilesMode mode) async {
    await _db
        .into(_db.preferences)
        .insertOnConflictUpdate(
          PreferencesCompanion.insert(
            scope: 'global',
            scopeId: 'global',
            key: _key(purpose),
            valueJson: jsonEncode(mode.name),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }
}
