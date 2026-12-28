import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/errors/import_error.dart';
import '../../domain/models/book.dart';
import '../../domain/models/book_group.dart';
import '../../domain/models/import_job.dart';
import '../../domain/repositories/book_repository.dart';
import '../../domain/services/document_platform.dart';
import '../../domain/use_cases/import_books.dart';
import 'cloud_store.dart';
import 'remote_kindle.dart' show invalidKindle;
import 'remote_file.dart';

String cloudMessage(Object error) {
  if (error is CloudError) return error.message;
  if (error is ImportFailure) return error.message;
  if (error is TimeoutException) return '网盘连接超时，请重试';
  if (error is HandshakeException) return '网盘安全连接失败，请检查服务器证书';
  if (error is FileSystemException) return '无法保存文件，请检查可用空间';
  if (error is FormatException) return '网盘或文件返回的数据格式不正确';
  return '网盘访问失败，请检查网络和账号授权';
}

/// 一个账号和远端路径只对应一项传输，不把签名直链、临时端口作为书籍身份。
class CloudDownload extends ChangeNotifier {
  CloudDownload(this.account, this.entry);
  final CloudAccount account;
  final RemoteEntry entry;
  final cancelToken = CancelToken();
  late Future<Book?> completed;
  RemoteClient? client;
  late int? total = entry.size;
  int bytes = 0;
  int bytesPerSecond = 0;
  Timer? _ticker;
  final _watch = Stopwatch();
  int _base = 0;
  double? get fraction =>
      (total ?? 0) > 0 ? (bytes / total!).clamp(0, 1) : null;

  static String size(int n) => n >= 1048576
      ? '${(n / 1048576).toStringAsFixed(2)} MB'
      : n >= 1024
      ? '${(n / 1024).toStringAsFixed(1)} KB'
      : '$n B';

  void received(int value) {
    bytes = value;
    if (_ticker != null) return;
    _base = value;
    _watch.start();
    // 按时间刷新，停流也能回落到 0。每次只重绘当前任务。
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final elapsed = _watch.elapsedMilliseconds;
      if (elapsed >= 750 || bytesPerSecond == 0 && bytes > _base) {
        bytesPerSecond = ((bytes - _base) * 1000 ~/ elapsed.clamp(1, 60000))
            .clamp(0, 1 << 40);
        _watch.reset();
        _base = bytes;
      }
      update();
    });
    update();
  }

  void stopMeter() {
    _ticker?.cancel();
    _ticker = null;
    _watch.stop();
    bytesPerSecond = 0;
    update();
  }

  String? error;
  Book? book;
  bool importing = false, done = false;
  bool get cancelled => cancelToken.isCancelled();
  String get status =>
      error ??
      (done
          ? book != null
                ? '已导入'
                : '已取消'
          : importing
          ? '正在导入'
          : '${fraction == null ? "" : "${(fraction! * 100).toStringAsFixed(1)}% · "}${size(bytesPerSecond)}/s\n'
                '${size(bytes)}${fraction == null ? "" : " / ${size(total!)}"}');
  void cancel() {
    cancelToken.cancelAll();
    client?.close();
  }

  void update() => notifyListeners();
}

class CloudDownloads extends ChangeNotifier {
  CloudDownloads(this.store, this.books, this.imports);
  final CloudStore store;
  final BookRepository books;
  final ImportBooksUseCase imports;
  final tasks = <String, CloudDownload>{};
  Future<void> _queue = Future.value();

  /// “打开本地书”只核对当前书架和文件。离线时也应能打开，不能隐式检查
  /// 远端版本，已移入私密分组或被删除的书也不能从下载任务绕过书架直接打开。
  Future<Book?> localCopy(CloudAccount account, RemoteEntry entry) async {
    final local = store.local(account.key(entry.path));
    if (local == null) return null;
    final book = await books.findById(local.book);
    if (book == null ||
        book.status != BookStatus.active ||
        book.groupId == privateGroupId ||
        book.localSourcePath != local.file ||
        !await File(local.file).exists()) {
      return null;
    }
    return book;
  }

  CloudDownload start(CloudAccount account, RemoteEntry entry) {
    final key = account.key(entry.path);
    final old = tasks[key];
    if (old != null && !old.done) return old;
    final task = CloudDownload(store.accounts[account.id] ?? account, entry);
    tasks[key] = task;
    task.completed = _queue.then((_) async {
      try {
        if (!task.cancelled) task.book = await _download(key, task);
      } catch (e) {
        if (!task.cancelled) task.error = cloudMessage(e);
      } finally {
        task.done = true;
        task.update();
        notifyListeners();
      }
      return task.book;
    });
    _queue = task.completed.then<void>((_) {});
    notifyListeners();
    return task;
  }

  Future<Book?> _download(String id, CloudDownload task) async {
    final account = task.account;
    if (!account.opds) return _import(id, task, task.entry);
    final connection = await store.connectCatalogBook(account, task.entry);
    task.client = connection.client;
    try {
      if (task.cancelled) return null;
      // 重试时重新查版本。只有同一版才能复用原有本地书或未完成的分段。
      final file = await connection.client.probe(download: true);
      if (task.cancelled) return null;
      task.total = file.size;
      final saved = await _import(id, task, file, connection);
      if (saved != null) store.rememberOpdsDownload(account, file, saved.id);
      return saved;
    } finally {
      task.client = null;
      await connection.close();
    }
  }

  Future<Book?> _import(
    String id,
    CloudDownload task,
    RemoteEntry file, [
    RemoteConnection<RemoteClient>? ready,
  ]) async {
    final account = task.account;
    final old = store.local(id);
    final previous = old == null ? null : await books.findById(old.book);
    if (previous?.groupId == privateGroupId) throw const CloudError('书架中已有此书');
    final same =
        previous != null &&
        previous.status != BookStatus.removed &&
        previous.localSourcePath == old?.file;
    if (same &&
        previous.status == BookStatus.active &&
        file.version != null &&
        old!.version == file.version &&
        await File(old.file).exists() &&
        (file.size == null || file.size == await File(old.file).length())) {
      return previous;
    }

    // 每次更新先放新文件。旧版要等书库重新解析成功后才能移除。
    final dir = Directory(p.join(store.folder.path, 'books', id));
    final part = File(
      p.join(dir.path, '${cloudKey(file.version ?? 'partial')}.part'),
    );
    final target = File(p.join(dir.path, '${const Uuid().v4()}${file.ext}'));
    if (await dir.exists()) {
      await for (final sibling in dir.list(followLinks: false)) {
        if (sibling is File &&
            sibling.path != part.path &&
            sibling.path.endsWith('.part')) {
          await sibling.delete();
        }
      }
    }
    final connection = ready ?? await store.connectBook(account, file);
    task.client = connection.client;
    try {
      if (task.cancelled) return null;
      await connection.client.download(
        file,
        part,
        ImportBooksUseCase.maxSourceBytes,
        task.received,
        onSize: (total) => task.total = total,
      );
    } finally {
      task.stopMeter();
      task.client = null;
      await connection.close();
    }
    if (task.cancelled) return null;
    final current = previous == null ? null : await books.findById(previous.id);
    if (current?.groupId == privateGroupId) throw const CloudError('书架中已有此书');
    await part.rename(target.path);
    task.importing = true;
    task.update();
    var committed = false;
    try {
      final replace =
          same &&
          current != null &&
          current.status != BookStatus.removed &&
          current.sourceHash == previous.sourceHash;
      final result = await imports.importOne(
        PickedDocument(
          uri: target.uri.toString(),
          name: file.name,
          sizeBytes: await target.length(),
        ),
        onProgress: (_) {},
        cancel: task.cancelToken,
        priority: true,
        reparse: replace,
        replaceBookId: replace ? current.id : null,
        onlyIfPresent: replace,
      );
      final bookId = result.bookId;
      if (bookId == null) {
        // 解析后的收尾也可能失败，先核对数据库，避免误删已经提交的本地来源。
        final saved = await books.findByHash(target.uri.toString());
        if (saved != null) {
          committed = true;
          store.remember(id, file, saved.id, target.path);
          return saved;
        }
        if (result.failure?.code == ImportErrorCode.invalidContainer &&
            (file.ext == '.mobi' || file.ext == '.azw3')) {
          throw invalidKindle;
        }
        throw CloudError(result.failure?.message ?? '导入未完成');
      }
      committed = true;
      store.remember(id, file, bookId, target.path);
      if (replace && old != null && p.isWithin(dir.path, old.file)) {
        await File(old.file).delete().catchError((_) => File(old.file));
      }
      return await books.findById(bookId);
    } finally {
      if (!committed && await target.exists()) await target.delete();
    }
  }

  bool busy(String id) =>
      tasks.values.any((t) => !t.done && t.account.id == id);
  void forget(String id) {
    tasks.removeWhere((_, t) => t.account.id == id && t.done);
    notifyListeners();
  }
}
