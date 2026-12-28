import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/models/locator.dart';
import '../database/app_database.dart';
import 'online_book.dart';
import 'webdav.dart';

/// 旧版网盘页只存章序、当时的页码和备注。换排版后页码不能当成文字偏移，
/// 保留原始记录，把书签和笔记挂到对应章开头，不为迁移下载其他章节。
Future<void> importOnlineMarks(OnlineBook source, AppDatabase db) async {
  if (source.marks.isEmpty || source.state['importedMarks'] == true) return;
  final rows = <AnnotationsCompanion>[];
  for (final mark in source.marks.entries) {
    final numbers = mark.key.split('/');
    final i = int.tryParse(numbers.first);
    // 旧 TXT 的 i 是 32 KiB 段号。保留旧坐标，选中时由内容会话重建原文位置。
    final txt = source.textIndex == null ? null : source.text;
    final kindle = source.text?.kindle;
    if (i == null ||
        i < 0 ||
        i >= (txt?.oldCount ?? kindle?.oldCount ?? source.count)) {
      continue;
    }
    final chapter = txt == null && kindle == null ? source.chapters[i] : null;
    final anchor = jsonEncode(
      Locator(
        bookId: source.id,
        contentVersion: 1,
        chapterId: chapter?.id ?? (kindle == null ? 'txt-$i' : 'kindle-$i'),
        blockId: source.pdf == null ? 'b0' : 'b1',
        utf16Offset: 0,
        resourceHref: chapter?.href,
      ).toJson(),
    );
    final note = mark.value.isNotEmpty;
    rows.add(
      AnnotationsCompanion.insert(
        id: cloudKey('cloud-mark:${source.id}:${mark.key}'),
        bookId: source.id,
        kind: note ? 'note' : 'bookmark',
        startLocatorJson: anchor,
        endLocatorJson: Value(note ? anchor : null),
        body: Value(mark.value),
        chapterTitle: Value(chapter?.title ?? ''),
        quote: Value(chapter?.title ?? ''),
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }
  if (rows.isEmpty) return;
  await db.batch(
    (batch) =>
        batch.insertAll(db.annotations, rows, mode: InsertMode.insertOrIgnore),
  );
  // 数据库之间不能共享事务。确定性 ID 使中断后重试也不会重复写入。
  source.state['importedMarks'] = true;
  source.store.saveReading(source.id, source.account.id, source.state);
}
