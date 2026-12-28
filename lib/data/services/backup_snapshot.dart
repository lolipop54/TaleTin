import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../../domain/models/backup_manifest.dart';
import '../../domain/models/book_group.dart';
import '../repositories/private_password.dart';
import '../../domain/models/backup_operation.dart';
import '../../domain/services/library_file_gate.dart';
import '../database/app_database.dart';
import 'backup_book_filter.dart';
import 'backup_worker.dart';
import 'backup_snapshot_files.dart';
import '../../engine/parsers/epub/publication_section_store.dart';
import 'backup_validation.dart';

class BackupSnapshot {
  const BackupSnapshot(this.directory, this.manifest, {this.scope});
  final Directory directory;
  final BackupManifest manifest;

  // 老自动快照清单可能包含在线书。显示可导出数量，保留原清单用于校验。
  final ({int count, bool hasOnline})? scope;
  int get bookCount => scope?.count ?? manifest.bookCount;

  Future<({int count, bool hasOnline})> exportScope() async {
    if (scope case final known?) return known;
    // 书架在线链接在数据库版本 8 才加入，旧库无须打开或迁移。
    if (manifest.databaseVersion < 8) {
      return (count: manifest.bookCount, hasOnline: false);
    }
    final path = p.join(directory.path, 'database', 'reader.sqlite');
    return Isolate.run(() {
      final db = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        final row = db
            .select(
              "SELECT COUNT(CASE WHEN status <> 'removed' AND NOT ($onlineBookSql) THEN 1 END) AS n, "
              "COUNT(CASE WHEN $onlineBookSql THEN 1 END) AS online FROM books",
            )
            .single;
        return (count: row['n'] as int, hasOnline: (row['online'] as int) > 0);
      } finally {
        db.close();
      }
    });
  }

  /// 自动快照可能来自另一书库。只读检查原快照，不回写失败次数或更改文件摘要。
  Future<({bool hasBooks, Map<String, dynamic>? password})> privacy() {
    final path = p.join(directory.path, 'database', 'reader.sqlite');
    return Isolate.run(() {
      final database = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        final books = database.select(
          "SELECT 1 FROM books WHERE group_id=? AND status<>'removed' AND NOT ($onlineBookSql) LIMIT 1",
          [privateGroupId],
        );
        final row = database.select(
          "SELECT value_json FROM preferences WHERE scope='global' AND scope_id='global' AND key=?",
          [privatePasswordKey],
        );
        return (
          hasBooks: books.isNotEmpty,
          password: row.isEmpty
              ? null
              : jsonDecode(row.first['value_json'] as String)
                    as Map<String, dynamic>,
        );
      } finally {
        database.close();
      }
    });
  }
}

/// 只复制持久数据；调用方先结算听书、位置与统计，再进入这个快照时点。
class BackupSnapshotService {
  BackupSnapshotService({
    required this.database,
    required this.root,
    required this.work,
    required this.gate,
    required this.availableBytes,
  });
  final AppDatabase database;
  final Directory root, work;
  final LibraryFileGate gate;
  final Future<int> Function(String path) availableBytes;

  Future<BackupSnapshot> create(
    BackupOperation operation, {
    bool filesAlreadyFrozen = false,
  }) async {
    operation.report('等待导入和删除完成', 0, 0);
    final release = filesAlreadyFrozen ? () {} : await gate.freeze();
    Directory? target;
    try {
      operation.check();
      final sources = <File>[];
      final external = <String, String>{};
      final missing = <String>[];
      final linked = <String>{};
      var total = 0;
      var storageVersion = 1;
      await work.create(recursive: true);
      var databaseBytes = 0;
      for (final suffix in ['', '-wal']) {
        final file = File(
          p.join(root.path, 'database', 'reader.sqlite$suffix'),
        );
        if (await file.exists()) databaseBytes += await file.length();
      }
      if (await availableBytes(work.path) <
          databaseBytes * 2 + 32 * 1024 * 1024) {
        throw const FileSystemException('空间不足，无法创建完整快照');
      }
      target = await work.createTemp('snapshot-');
      final dbFile = File(p.join(target.path, 'database', 'reader.sqlite'));
      await dbFile.parent.create(recursive: true);
      operation.report('生成数据库快照', 0, 0);
      await database.customStatement('VACUUM INTO ?', [dbFile.path]);
      // 显式同步输出，避免依赖不同 SQLite 版本的 VACUUM fsync 行为。
      final handle = await dbFile.open(mode: FileMode.append);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
      final snapshotDb = AppDatabase.openFile(dbFile);
      final selection = BackupBookSelection();
      late int bookCount;
      try {
        // 先按一致副本排除在线书，后面的原件、文件大小、分组和数量都以这份副本为准。
        await selection.filterCopy(snapshotDb, operation, ordinaryOnly: false);
        for (final book in await snapshotDb.select(snapshotDb.books).get()) {
          if (book.status != 'removed' &&
              {'mobi', 'azw3'}.contains(book.format)) {
            final manifest = File(
              p.join(
                root.path,
                'library',
                book.id,
                'content',
                '${book.contentVersion}',
                'manifest.json',
              ),
            );
            if (await manifest.exists() &&
                ((jsonDecode(await manifest.readAsString())
                            as Map)['sourceIndex']
                        as Map?)?['version'] ==
                    2) {
              storageVersion = 2;
            }
          }
          if (book.status == 'removed' ||
              !book.sourceHash.startsWith('file:')) {
            continue;
          }
          linked.add(book.id);
          final path = Uri.parse(book.sourceHash).toFilePath();
          final file = File(path);
          if ((book.status == 'active' || book.status == 'preparing') &&
              await file.exists()) {
            external[path] = 'library/${book.id}/source.${book.format}';
            total += await file.length();
          } else {
            missing.add(book.id);
          }
        }
        for (final id in missing) {
          await snapshotDb.customStatement(
            "UPDATE books SET status = 'contentMissing' WHERE id = ?",
            [id],
          );
        }
        // 以真正在快照里的归属为准，旧版只认识格式 1、2，不能把这些书当普通书导入。
        final privateBooks =
            await (snapshotDb.select(snapshotDb.books)
                  ..where((b) => b.groupId.equals(privateGroupId))
                  ..limit(1))
                .getSingleOrNull();
        final password =
            await (snapshotDb.select(snapshotDb.preferences)
                  ..where((p) => p.key.equals(privatePasswordKey))
                  ..limit(1))
                .getSingleOrNull();
        if (privateBooks != null || password != null) {
          storageVersion = BackupManifest.formatVersion;
        }
        bookCount =
            (await snapshotDb
                    .customSelect(
                      "SELECT COUNT(*) AS n FROM books WHERE status <> 'removed'",
                    )
                    .getSingle())
                .read<int>('n');
        if ((await snapshotDb
                        .customSelect('PRAGMA integrity_check')
                        .getSingle())
                    .data
                    .values
                    .single !=
                'ok' ||
            (await snapshotDb.customSelect('PRAGMA foreign_key_check').get())
                .isNotEmpty) {
          throw const FormatException('数据库快照完整性检查失败');
        }
      } finally {
        await snapshotDb.close();
      }
      final dictionaries = File(
        p.join(root.path, 'library', 'dictionaries', 'sources.json'),
      );
      final dictionaryIds = await dictionaries.exists()
          ? {
              for (final row
                  in (jsonDecode(await dictionaries.readAsString())['imports']
                          as List? ??
                      []))
                row['id'],
            }
          : const <String>{};
      for (final name in ['library', 'fonts']) {
        final directory = Directory(p.join(root.path, name));
        if (!await directory.exists()) continue;
        await for (final entity in directory.list(
          recursive: true,
          followLinks: false,
        )) {
          operation.check();
          if (entity is Link) {
            throw const FileSystemException('持久数据目录包含链接，无法安全备份');
          }
          if (entity is File) {
            final parts = p.split(p.relative(entity.path, from: root.path));
            if (selection.skipsFile(parts)) {
              continue;
            }
            if (parts.length >= 3 &&
                parts[0] == 'library' &&
                parts[1] == 'dictionaries') {
              if (parts.length == 3 && parts[2] != 'sources.json') continue;
              if (parts.length >= 4 &&
                  (!dictionaryIds.contains(parts[2]) ||
                      (parts.length == 4 && parts[3] == 'keys.index'))) {
                continue;
              }
            }
            if (parts.length >= 6 &&
                parts[0] == 'library' &&
                parts[2] == 'content' &&
                PublicationSectionStore.derivedFolders.contains(parts[4])) {
              continue;
            }
            // 路径记录不能指回旧手机；原书由上面的有效来源名单单独加入。
            if (parts.length == 3 &&
                parts.first == 'library' &&
                linked.contains(parts[1]) &&
                parts.last.startsWith('source.')) {
              continue;
            }
            sources.add(entity);
            total += await entity.length();
          }
        }
      }
      if (sources.length + external.length + 1 > BackupManifest.maxFiles ||
          total > BackupManifest.maxBytes) {
        throw const FormatException('备份超过 20 万文件或 32 GiB 支持范围');
      }
      if (await availableBytes(work.path) < total + 32 * 1024 * 1024) {
        throw const FileSystemException('空间不足，无法创建完整快照');
      }
      final sourceRoot = root.path, targetRoot = target.path;
      final paths = sources.map((file) => file.path).toList();
      final entries = await runBackupWorker(
        work,
        operation,
        (progress, cancel) => copyBackupFiles(
          sourceRoot,
          targetRoot,
          paths,
          total,
          progress,
          cancel,
          external: external,
        ),
      );
      final manifest = BackupManifest(
        databaseVersion: database.schemaVersion,
        createdAt: DateTime.now().toUtc(),
        bookCount: bookCount,
        files: entries,
        storageVersion: storageVersion,
      );
      // 创建与恢复共用校验规则，不能导出一个自己无法恢复的备份。
      BackupManifest.fromJson(
        manifest.toJson(),
        supportedDatabaseVersion: database.schemaVersion,
      );
      await validateBackupDatabase(
        target,
        manifest,
        verifySourceRecipes: false,
      );
      final manifestFile = File(p.join(target.path, 'manifest.json.next'));
      await manifestFile.writeAsString(
        jsonEncode(manifest.toJson()),
        flush: true,
      );
      await manifestFile.rename(p.join(target.path, 'manifest.json'));
      return BackupSnapshot(
        target,
        manifest,
        scope: (count: bookCount, hasOnline: false),
      );
    } catch (_) {
      if (target != null && await target.exists()) {
        await target.delete(recursive: true);
      }
      rethrow;
    } finally {
      release();
    }
  }
}
