import 'package:drift/drift.dart';

import '../../../domain/models/book.dart';
import '../../../domain/models/book_group.dart';
import '../../database/app_database.dart';

/// 只查能展示状态的书籍编号。不能为了几个图标重复载入书架、检查文件或透露私密分组。
Future<Set<String>> opdsPublicBooks(
  AppDatabase db,
  Iterable<String> books,
) async {
  final ids = books.toSet().toList();
  final visible = <String>{};
  final t = db.books;
  // 只查本账号曾选过的书。分批限制 SQL 参数个数，兼容不同设备的 SQLite。
  for (var start = 0; start < ids.length; start += 500) {
    final query = db.selectOnly(t)
      ..addColumns([t.id])
      ..where(
        t.id.isIn(ids.skip(start).take(500)) &
            t.status.equals(BookStatus.active.code) &
            (t.groupId.isNull() | t.groupId.equals(privateGroupId).not()),
      );
    visible.addAll((await query.get()).map((r) => r.read(t.id)!));
  }
  return visible;
}
