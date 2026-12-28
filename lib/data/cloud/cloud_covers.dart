import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/book.dart';
import '../../domain/services/library_file_gate.dart';
import '../../engine/parsers/epub/image_sniff.dart';
import '../database/app_database.dart';
import 'cloud_store.dart';
import 'online_book.dart';
import '../../domain/services/publication_file.dart';
import 'remote_file.dart';

/// 在线书封面归书库所有。手动选择的图库图片和预设依然优先，由原书架负责显示。
class CloudCovers {
  CloudCovers(this.store, this.db, this.root, this.gate);
  final CloudStore store;
  final AppDatabase db;
  final String root;
  final LibraryFileGate gate;
  final _pending = <String>{};
  final _checked = <String>{};
  final _reading = <OnlineBook>{};
  Timer? _timer;
  OnlineBook? _background;
  bool _disposed = false;

  static bool missing(Book book) =>
      book.isOnline &&
      book.coverPath == null &&
      const {'epub', 'mobi', 'azw3', 'zip', 'cbz'}.contains(book.format.code);

  // 由书库列表变化触发一次，不从列表项 build 触发。没封面或断网不循环请求。
  void restore(List<Book> books) {
    final missingIds = books.where(missing).map((b) => b.id).toSet();
    _pending.retainAll(missingIds);
    _pending.addAll(missingIds.difference(_checked));
    _schedule();
  }

  void attach(OnlineBook book) {
    _reading.add(book);
    _timer?.cancel();
    _timer = null;
    if (_background case final current?) {
      _checked.remove(current.id);
      _pending.add(current.id);
      current.abort();
    }
    if (!book.entry.directory &&
        book.entry.ext != '.txt' &&
        book.entry.ext != '.pdf') {
      book.onFirstPage = save;
    }
    book.onClosed = () {
      _reading.remove(book);
      _schedule();
    };
  }

  void _schedule() {
    if (_disposed ||
        _reading.isNotEmpty ||
        _pending.isEmpty ||
        _background != null) {
      return;
    }
    _timer ??= Timer(const Duration(milliseconds: 1200), () {
      _timer = null;
      unawaited(_next());
    });
  }

  Future<void> _next() async {
    final id = _pending.firstOrNull;
    if (id == null || _disposed || _reading.isNotEmpty) return;
    _pending.remove(id);
    _checked.add(id);
    try {
      final link = store.link(id);
      // OPDS 只在主动浏览或开书时取得封面，启动和滚动书架不访问书库。
      if (link.directory || link.account.opds) return;
      final job = _background = OnlineBook(
        store,
        link.account,
        RemoteEntry(link.path),
        bookId: id,
        refresh: true,
      );
      await withReadPriority(ReadPriority.indexing, () async {
        await job.open();
        if (!_disposed && _reading.isEmpty) await save(job);
      });
    } on Object {
      // 旧链接失效、加密或离线时保留占位图。下次正常打开书时再试。
    } finally {
      final job = _background;
      if (job != null) await job.close(background: true).onError((_, _) {});
      _background = null;
      _schedule();
    }
  }

  Future<void> save(OnlineBook source) async {
    if (_disposed || source.entry.directory) return;
    try {
      final bytes = await source.cover();
      if (_disposed || bytes == null || source.validationError != null) return;
      await saveImage(
        source.id,
        source.sourceHash,
        bytes,
        version: source.entry.version,
      );
    } on Object {
      // 封面损坏或用户已退出时，不能让可读的正文跟着失败。
    }
  }

  Future<void> saveImage(
    String id,
    String hash,
    Uint8List bytes, {
    String? version,
  }) async {
    if (_disposed) return;
    try {
      final size = sniffBitmapSize(bytes);
      final mime = sniffBitmapMime(bytes);
      if (size == null || mime == null || size.width <= 0 || size.height <= 0) {
        return;
      }
      final release = await gate.enter();
      final unlock = await gate.enterBook(id);
      try {
        // 只更新原来的在线记录。后台读取期间删书、移除账号不能留下新副本。
        Expression<bool> same($BooksTable t) =>
            t.id.equals(id) &
            t.sourceHash.equals(hash) &
            t.status.equals(BookStatus.active.code);
        final row = await (db.select(db.books)..where(same)).getSingleOrNull();
        if (_disposed || row == null) return;
        final key = version ?? '${bytes.length}';
        final name =
            'online-cover-${cloudKey(key).substring(0, 20)}.${mime.split('/').last}';
        final directory = Directory(p.join(root, id));
        final target = File(p.join(directory.path, name));
        if (row.coverPath == name && await target.exists()) return;
        await directory.create(recursive: true);
        final temp = File('${target.path}.part');
        try {
          await temp.writeAsBytes(bytes);
          await temp.rename(target.path);
          final changed = await (db.update(db.books)..where(same)).write(
            BooksCompanion(
              coverPath: Value(name),
              coverWidth: Value(size.width),
              coverHeight: Value(size.height),
            ),
          );
          if (changed == 0) {
            await target.delete();
            return;
          }
          _pending.remove(id);
          final old = row.coverPath;
          if (old != null &&
              old != name &&
              old.startsWith('online-cover-') &&
              p.basename(old) == old) {
            final previous = File(p.join(directory.path, old));
            if (await previous.exists()) await previous.delete();
          }
        } finally {
          if (await temp.exists()) await temp.delete();
        }
      } finally {
        unlock();
        release();
      }
    } on Object {
      // 封面损坏或用户已退出时，不能让可读的正文跟着失败。
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _background?.abort();
    _pending.clear();
  }
}
