import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;

import '../../domain/models/backup_manifest.dart';
import '../../domain/models/backup_operation.dart';
import '../../domain/models/book.dart';
import '../../domain/models/book_cover_choice.dart';
import '../../domain/models/book_group.dart';
import '../../domain/rules/achievement_rules.dart';
import '../database/app_database.dart';
import '../repositories/book_cover_repository.dart';
import '../repositories/drift_achievement_repository.dart';
import '../repositories/drift_reading_statistics_repository.dart';
import '../repositories/private_password.dart';
import 'backup_snapshot_files.dart';
import 'backup_validation.dart';

// 与 Book.isOnlineSource 的前缀判断一致。GLOB 区分大小写，旧书的摘要和下载到本地的 file: 均保留。
const onlineBookSql = "source_hash GLOB '${Book.onlineSourcePrefix}*'";

class BackupBookSelection {
  final excluded = <String>{};
  final _omittedCovers = <String>{};

  bool skipsFile(List<String> parts) =>
      parts.length >= 2 &&
      parts.first == 'library' &&
      (excluded.contains(parts[1]) ||
          (_omittedCovers.isNotEmpty &&
              _omittedCovers.contains(parts.skip(1).join('/'))));

  /// 只允许在备份数据库副本上调用。生成快照和重新导出旧快照都排除在线书，
  /// 选择普通备份时再排除本地隐私书及分组资料。
  Future<void> filterCopy(
    AppDatabase db,
    BackupOperation operation, {
    required bool ordinaryOnly,
  }) async {
    final condition = ordinaryOnly
        ? '$onlineBookSql OR group_id=?'
        : onlineBookSql;
    final rows = await db
        .customSelect(
          'SELECT id FROM books WHERE $condition',
          variables: [if (ordinaryOnly) Variable.withString(privateGroupId)],
        )
        .get();
    excluded.addAll(rows.map((row) => row.read<String>('id')));
    if (excluded.isEmpty && !ordinaryOnly) return;
    operation.check();
    if (excluded.isNotEmpty) {
      // 图库是全库共用的，不能丢掉仍被其他书或格式默认封面使用的同一张图。
      final ids = await db.customSelect('SELECT id FROM books').get();
      final covers = await DriftBookCoverRepository.load(
        db,
        ids.map((r) => r.read<String>('id')),
      );
      final shared = <String?>{
        for (final c in (await DriftBookCoverRepository.loadDefaults(
          db,
        )).values)
          c.imagePath,
      };
      for (final entry in covers.entries) {
        final image = entry.value.imagePath;
        if (image == null || !BookCoverChoice.isLibraryImage(image)) continue;
        if (excluded.contains(entry.key)) {
          _omittedCovers.add(image);
        } else {
          shared.add(image);
        }
      }
      _omittedCovers.removeAll(shared);
    }
    await db.customStatement('PRAGMA secure_delete=ON');
    await db.transaction(() async {
      if (excluded.isNotEmpty) {
        await _removeBooks(db, operation, condition, ordinaryOnly);
      }
      if (ordinaryOnly) {
        await db.customStatement(
          'DELETE FROM preferences WHERE key IN (?, ?)',
          [privatePasswordKey, 'privateGroup'],
        );
      }
    });
    operation.check();
    // 整理数据库，避免原书名、批注和密码校验记录残留在 SQLite 空闲页。
    await db.customStatement('VACUUM');
  }
}

/// 历史快照不可改写。只另存数据库和清单，保留的原件从快照直接打包。
Future<BackupManifest> filteredBackup(
  Directory root,
  BackupManifest original,
  Directory target,
  BackupOperation operation, {
  required bool ordinaryOnly,
}) async {
  operation.report(ordinaryOnly ? '准备普通书籍' : '准备本地书籍', 0, 0);
  const dbPath = 'database/reader.sqlite';
  final file = File('${target.path}/$dbPath');
  await file.parent.create(recursive: true);
  await File('${root.path}/$dbPath').copy(file.path);
  final expected = original.files.firstWhere((e) => e.path == dbPath);
  if ((await hashBackupFileInBackground(file.path, target.path)).sha256 !=
      expected.sha256) {
    throw const FormatException('备份数据库与原快照不符');
  }
  operation.check();
  final db = AppDatabase.openFile(file);
  final selection = BackupBookSelection();
  late final int count;
  try {
    await selection.filterCopy(db, operation, ordinaryOnly: ordinaryOnly);
    count =
        (await db
                .customSelect(
                  "SELECT COUNT(*) AS n FROM books WHERE status <> 'removed'",
                )
                .getSingle())
            .read<int>('n');
  } finally {
    await db.close();
  }
  operation.check();
  final database = await hashBackupFileInBackground(file.path, target.path);
  final files = <BackupEntry>[database];
  var version = !ordinaryOnly && original.storageVersion == 3 ? 3 : 1;
  for (final entry in original.files) {
    final path = entry.path;
    if (path == dbPath || selection.skipsFile(path.split('/'))) continue;
    if (version == 1 && path.endsWith('/mobi.index')) version = 2;
    files.add(entry);
  }
  final manifest = BackupManifest(
    databaseVersion: AppDatabase.currentSchemaVersion,
    createdAt: original.createdAt,
    bookCount: count,
    files: files,
    storageVersion: version,
  );
  await validateBackupDatabase(
    root,
    manifest,
    databaseFile: file,
    verifySourceRecipes: false,
  );
  operation.check();
  await File('${target.path}/manifest.json')
      .writeAsString(jsonEncode(manifest.toJson()), flush: true);
  return manifest;
}

Future<void> _removeBooks(
  AppDatabase db,
  BackupOperation operation,
  String condition,
  bool ordinaryOnly,
) async {
  final omittedIds = 'SELECT id FROM books WHERE $condition';
  final sessions =
      'SELECT id FROM reading_sessions WHERE book_id IN ($omittedIds)';
  final days = await db
      .customSelect(
        'SELECT DISTINCT local_date FROM reading_segments WHERE session_id IN ($sessions)',
        variables: [if (ordinaryOnly) Variable.withString(privateGroupId)],
      )
      .get();
  // 统计、读完历史和偏好不会随书籍级联删除，必须在删除书籍之前处理。
  final removedCompletions = await db.customUpdate(
    'DELETE FROM book_completions WHERE book_id IN ($omittedIds)',
    variables: [if (ordinaryOnly) Variable.withString(privateGroupId)],
  );
  for (final statement in [
    'DELETE FROM reading_segments WHERE session_id IN ($sessions)',
    'DELETE FROM reading_sessions WHERE book_id IN ($omittedIds)',
    'DELETE FROM preferences WHERE scope_id IN ($omittedIds)',
    'DELETE FROM books WHERE $condition',
  ]) {
    operation.check();
    await db.customStatement(statement, [if (ordinaryOnly) privateGroupId]);
  }
  await DriftReadingStatisticsRepository(db)
      .rebuildDays(days.map((row) => row.read<String>('local_date')));
  operation.check();
  // 只重算受影响的勋章。没有阅读记录的在线链接不能改变既有本地成就。
  if (days.isEmpty && removedCompletions == 0) return;
  final facts = await DriftAchievementRepository(db).readFacts();
  for (final rule in achievementRules) {
    if (rule.metric == AchievementMetric.completed
        ? removedCompletions == 0
        : days.isEmpty) {
      continue;
    }
    final value = facts.value(rule.metric);
    if (value < rule.target) {
      await db.customStatement(
        'DELETE FROM achievements WHERE achievement_id=?',
        [rule.id],
      );
    } else {
      await db.customStatement(
        'UPDATE achievements SET progress_snapshot=min(progress_snapshot, ?) WHERE achievement_id=?',
        [value, rule.id],
      );
    }
  }
}
