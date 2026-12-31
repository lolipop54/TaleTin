import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/book_group.dart';
import '../../domain/repositories/book_repository.dart';
import '../database/app_database.dart';

/// 由书籍提交事务调用。已分组（包括准备期间手动移动）的书不改归属。
Future<void> assignFolderGroup(AppDatabase db, ImportCommit commit) async {
  final name = commit.folderGroup;
  if (name == null || commit.book.groupId != null) return;
  final id = commit.book.id;
  final current =
      await (db.selectOnly(db.books)
            ..addColumns([db.books.groupId])
            ..where(db.books.id.equals(id)))
          .getSingle();
  if (current.read(db.books.groupId) != null) return;
  final row = await db
      .customSelect(
        'SELECT id FROM book_groups WHERE name = ?',
        variables: [Variable.withString(name)],
      )
      .getSingleOrNull();
  var group = row?.read<String>('id');
  if (group == null) {
    // 扫描确认后用户仍可能改名，提交时再次排除私密分组。
    final private =
        await (db.select(db.preferences)..where(
              (p) =>
                  p.scope.equals('global') &
                  p.scopeId.equals('global') &
                  p.key.equals('privateGroup'),
            ))
            .getSingleOrNull();
    final reserved = private == null
        ? defaultPrivateGroup.name
        : jsonDecode(private.valueJson)['name'];
    if (name == reserved) return;
    group = const Uuid().v4();
    await db.customStatement(
      'INSERT INTO book_groups(id,name,sort_order) SELECT ?,?,COUNT(*) FROM book_groups',
      [group, name],
    );
    db.notifyUpdates({const TableUpdate('book_groups')});
  }
  if (group != privateGroupId) {
    await (db.update(db.books)
          ..where((b) => b.id.equals(id) & b.groupId.isNull()))
        .write(BooksCompanion(groupId: Value(group)));
  }
}
