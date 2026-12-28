import 'dart:io';
import 'dart:typed_data';

import '../../domain/services/publication_file.dart';

/// 本地解码工作线程保留顺序读快速路径，定位和读取不会在 await 间交错。
class LocalPublicationFile extends PublicationFile {
  LocalPublicationFile._(this._file, this.length, this.version);
  final RandomAccessFile _file;
  @override
  final int length;
  @override
  final Object version;
  factory LocalPublicationFile.openSync(File source, Object version) {
    final handle = source.openSync();
    try {
      return LocalPublicationFile._(handle, handle.lengthSync(), version);
    } catch (_) {
      handle.closeSync();
      rethrow;
    }
  }
  @override
  bool available(int offset, int count) =>
      !released && offset >= 0 && count >= 0 && offset + count <= length;
  int _position = 0;
  Uint8List readSync(int offset, int count) {
    if (!available(offset, count)) throw const FormatException('文件区间已失效');
    if (_position != offset) _file.setPositionSync(offset);
    final data = _file.readSync(count);
    _position = offset + data.length;
    if (data.length != count) throw const FormatException('文件读取不完整');
    return data;
  }

  @override
  Future<Uint8List> readExact(
    int offset,
    int count, {
    ReadPriority priority = ReadPriority.visible,
    ReadCancellation? cancel,
  }) async => readSync(offset, count);
  @override
  Future<void> release() {
    if (!released) _file.closeSync();
    return super.release();
  }
}
