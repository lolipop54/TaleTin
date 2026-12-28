import 'dart:async';
import 'dart:typed_data';

enum ReadPriority { visible, adjacent, indexing }

/// 解析器可能间接读取多个区间，让这些读取继承发起任务的优先级。
ReadPriority get currentReadPriority =>
    Zone.current[ReadPriority] as ReadPriority? ?? ReadPriority.visible;
Future<T> withReadPriority<T>(
  ReadPriority priority,
  Future<T> Function() action,
) => runZoned(action, zoneValues: {ReadPriority: priority});

/// 只取消这次需求。相同字节可能同时被正文、朗读与预读持有。
class ReadCancellation {
  final _signal = Completer<void>();
  bool get cancelled => _signal.isCompleted;
  void cancel() {
    if (!cancelled) _signal.complete();
  }

  Future<T> wait<T>(Future<T> work) => Future.any([
    work,
    _signal.future.then<T>((_) => throw const ReadCancelled()),
  ]);
}

class ReadCancelled implements Exception {
  const ReadCancelled();
}

/// 句柄固定到单个版本。解析器只读取已验证的字节，不能读到缓存空洞。
abstract class PublicationFile {
  int get length;
  Object get version;
  bool available(int offset, int count);
  int get chunk => 65536;
  bool get highLatency => false;
  bool _released = false;
  bool get released => _released;

  Future<Uint8List> read(int offset, int count) => readAt(offset, count);

  /// 精确读取。超出 EOF 单独报错，调用方不能把它当成成功的空内容。
  Future<Uint8List> readAt(
    int offset,
    int count, {
    ReadPriority priority = ReadPriority.visible,
    ReadCancellation? cancel,
  }) async {
    if (_released || cancel?.cancelled == true) throw const ReadCancelled();
    if (offset < 0 || count < 0 || offset + count > length) {
      throw RangeError('读取范围超出文件');
    }
    if (priority == ReadPriority.indexing) {
      await Future<void>.delayed(Duration.zero);
      if (_released || cancel?.cancelled == true) throw const ReadCancelled();
    }
    final task = readExact(offset, count, priority: priority, cancel: cancel);
    final bytes = await (cancel?.wait(task) ?? task);
    if (_released || cancel?.cancelled == true) throw const ReadCancelled();
    if (bytes.length != count) throw const FormatException('读取不完整');
    return bytes;
  }

  Future<Uint8List> readExact(
    int offset,
    int count, {
    ReadPriority priority = ReadPriority.visible,
    ReadCancellation? cancel,
  });

  Future<void> prefetch(
    int offset,
    int count, {
    ReadCancellation? cancel,
  }) async {
    if (available(offset, count)) return;
    await readAt(
      offset,
      count,
      priority: ReadPriority.adjacent,
      cancel: cancel,
    );
  }

  Future<void> release() async {
    _released = true;
  }

  /// PDFium 要求失败时返回 0，异常不能越过原生回调边界。
  Future<int> fill(Uint8List output, int position, int count) async {
    try {
      output.setAll(0, await read(position, count));
      return count;
    } catch (_) {
      return 0;
    }
  }
}
