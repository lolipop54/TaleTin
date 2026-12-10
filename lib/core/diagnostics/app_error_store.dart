import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../platform/channels/windows_app_storage.dart';

/// 错误与退出过程分别轮换，不放进书库或可清理的阅读缓存。
class AppErrorStore {
  AppErrorStore({
    Future<Directory> Function()? directory,
    this.maxBytes = 524288,
    this.exitMaxBytes = 131072,
  }) : _directory = directory ?? _defaultDirectory;

  static Future<Directory> _defaultDirectory() async =>
      windowsSideBySideStorageRoot ?? await getApplicationSupportDirectory();

  final Future<Directory> Function() _directory;
  final int maxBytes;
  final int exitMaxBytes;
  final Map<String, Object?> environment = {};
  Future<void> _tail = Future.value();

  // 导出快照与轮换也共用写入顺序，避免导出期间某份文件被新错误重命名。
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<File> _file(String name) async {
    final root = await _directory();
    final folder = Directory('${root.path}/diagnostics');
    await folder.create(recursive: true);
    return File('${folder.path}/$name');
  }

  Future<void> append(Map<String, Object?> event) =>
      _serial(() => _append(event, 'errors', maxBytes));

  Future<String> windowsReaderTracePath() async =>
      (await _file('reader-window.jsonl')).path;

  /// 正常退出过程单独轮换，不能挤掉真实异常，也不进入错误提示队列。
  Future<void> appendReaderExit(Map<String, Object?> event) =>
      _serial(() => _append(event, 'reader-exit', exitMaxBytes));

  Future<void> appendListeningFollow(Map<String, Object?> event) =>
      _serial(() => _append(event, 'listening-follow', exitMaxBytes));

  /// 翻页状态批次单独轮换，不能覆盖真实异常；每次批量落盘只同步一次。
  Future<void> appendReaderTurnState(
    List<Map<String, Object?>> records, {
    bool includeWheel = false,
  }) => _serial(() async {
    await _append(
      {'kind': 'readerTurnStateBatch', 'records': records},
      'reader-turn-state',
      1048576,
    );
    if (!includeWheel) return;
    // 高频动画帧会使通用日志较快轮换。把滚轮及其异步步骤单独留下。
    final wheel = records.where((r) {
      final event = r['event'];
      return event is String &&
          (event.startsWith('wheel.') ||
              event.startsWith('step.') &&
                  (r['details'] as Map?)?['wheelId'] != null);
    }).toList();
    if (wheel.isNotEmpty) {
      await _append({'records': wheel}, 'reader-wheel', 1048576);
    }
  });

  Future<void> appendReaderRecovery(Map<String, Object?> event) =>
      _serial(() => _append(event, 'reader-recovery', 1048576));

  Future<void> appendBookOpening(Map<String, Object?> event) => _serial(
    () => _append(
      event,
      event['kind'] == 'pdfOpening' ? 'pdf-opening' : 'book-opening',
      exitMaxBytes,
    ),
  );

  Future<void> _append(
    Map<String, Object?> event,
    String name,
    int limit,
  ) async {
    final file = await _file('$name.jsonl');
    final bytes = utf8.encode('${jsonEncode(event)}\n');
    if (await file.exists() && await file.length() + bytes.length > limit) {
      final previous = await _file('$name.previous.jsonl');
      if (await previous.exists()) await previous.delete();
      await file.rename(previous.path);
    }
    // 崩溃可能打断上一条写入；先分开残留行，不能把下一条记录接进半个JSON。
    if (await file.exists() && await file.length() > 0) {
      final input = await file.open();
      var terminated = false;
      try {
        await input.setPosition(await input.length() - 1);
        terminated = await input.readByte() == 10;
      } finally {
        await input.close();
      }
      if (!terminated) {
        await file.writeAsBytes([10], mode: FileMode.append, flush: true);
      }
    }
    await file.writeAsBytes(bytes, mode: FileMode.append, flush: true);
  }

  Future<String> exportText() => _serial(_exportText);

  Future<String> _exportText() async {
    final result = StringBuffer()
      ..writeln('TaleTin 本地错误日志')
      ..writeln(
        jsonEncode({
          'exportedAt': DateTime.now().toIso8601String(),
          'environment': environment,
        }),
      );
    for (final name in [
      'errors.previous.jsonl',
      'errors.jsonl',
      'reader-exit.previous.jsonl',
      'reader-exit.jsonl',
      'listening-follow.previous.jsonl',
      'listening-follow.jsonl',
      'reader-recovery.previous.jsonl',
      'reader-recovery.jsonl',
      'reader-turn-state.previous.jsonl',
      'reader-turn-state.jsonl',
      if (Platform.isWindows) ...[
        'reader-wheel.previous.jsonl',
        'reader-wheel.jsonl',
        'reader-window.previous.jsonl',
        'reader-window.jsonl',
      ],
      'pdf-opening.previous.jsonl',
      'pdf-opening.jsonl',
      'book-opening.previous.jsonl',
      'book-opening.jsonl',
    ]) {
      final file = await _file(name);
      if (await file.exists()) {
        result.write(
          utf8.decode(await file.readAsBytes(), allowMalformed: true),
        );
      }
    }
    return result.toString();
  }
}
