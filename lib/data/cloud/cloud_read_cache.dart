import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:path/path.dart' as p;

import '../services/publication_cache.dart';
import 'remote_file.dart';

/// 与本地书共用可清理的 reading 目录及容量上限。文件名只含摘要与偏移。
/// 所有读写都允许落空，被系统清理、空间不足均不影响正常从服务器取书。
class CloudReadCache {
  CloudReadCache(this.root, this.book, this.source)
    : _dir = Directory(p.join(root, 'reading', book, 'cloud'));
  final String root, book, source;
  final Directory _dir;
  final _writes = <Future<void>>{};
  int _added = 0;
  bool _finished = false;
  static int _serial = 0;

  static bool reusable(RemoteEntry entry) =>
      (entry.size ?? 0) > 0 &&
      (entry.strongTag != null || entry.modified != null);

  Future<RemoteEntry?> snapshot(String path) async {
    final bytes = await read(source, -1);
    if (bytes == null) return null;
    try {
      final info = jsonDecode(utf8.decode(bytes));
      if (info case [int size, String? tag, String? modified]) {
        final entry = RemoteEntry(
          path,
          size: size,
          etag: tag,
          modified: modified,
        );
        if (reusable(entry)) return entry;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  // 只缓存本层的文件名，读取时用原来的目录重建路径，不接受跨目录的记录。
  Future<List<RemoteEntry>?> album(String path) async {
    final bytes = await read(source, -1);
    if (bytes == null) return null;
    try {
      final items = jsonDecode(utf8.decode(bytes));
      if (items is! List || items.isEmpty) return null;
      final pages = <RemoteEntry>[];
      for (final item in items) {
        if (item case [String name, int size, String? tag, String? modified]) {
          if (name.contains('/') || name.contains('\\')) return null;
          final page = RemoteEntry(
            p.posix.join(path, name),
            size: size,
            etag: tag,
            modified: modified,
          );
          if (!page.image || !reusable(page)) return null;
          pages.add(page);
        } else {
          return null;
        }
      }
      return pages;
    } on FormatException {
      return null;
    }
  }

  void rememberAlbum(Iterable<RemoteEntry> files) {
    if (files.isEmpty || !files.every(reusable)) {
      invalidate().ignore();
      return;
    }
    put(
      source,
      -1,
      utf8.encode(
        jsonEncode([
          for (final item in files)
            [item.name, item.size, item.etag, item.modified],
        ]),
      ),
    );
  }

  void remember(RemoteEntry entry) {
    if (reusable(entry)) {
      put(source, -1, utf8.encode(entry.version!));
    } else {
      invalidate().ignore();
    }
  }

  Future<void> invalidate() async {
    try {
      await _file(source, -1).delete();
    } on FileSystemException {
      // 已被容量清理回收。
    }
  }

  File _file(String key, int start) => File(p.join(_dir.path, '$key-$start'));

  /// 分节沿用本地格式，放在同一阅读缓存内。关书时等待写完，仍受总容量限制。
  String get sectionRoot => p.join(_dir.path, PublicationCache.contentRevision);
  void prepareSections(Future<int> Function() persist) {
    late final Future<void> task;
    task = Future<void>(() async {
      try {
        final written = await persist();
        _added += written;
        if (_added > 0) await _trim();
      } on FileSystemException {
        // 可被清掉的分节不会影响正在使用的内存正文。
      }
    }).whenComplete(() => _writes.remove(task));
    _writes.add(task);
  }

  // 大照片的逐字节校验不要占用翻页的 UI 线程。
  static Future<int> _checksum(Uint8List data) async {
    if (data.length < 512 * 1024) return getCrc32(data);
    return Isolate.run(() => getCrc32(data));
  }

  Future<Uint8List?> read(String key, int start, [int? length]) async {
    final file = _file(key, start);
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length < 4 || length != null && bytes.length != length + 4) {
        return null;
      }
      final data = Uint8List.sublistView(bytes, 4);
      if (ByteData.sublistView(bytes).getUint32(0) != await _checksum(data)) {
        return null;
      }
      file.setLastModified(DateTime.now()).ignore();
      return data;
    } on FileSystemException {
      return null;
    }
  }

  void put(String key, int start, Uint8List bytes) {
    late final Future<void> work;
    work = _write(
      _file(key, start),
      bytes,
    ).whenComplete(() => _writes.remove(work));
    _writes.add(work);
  }

  Future<void> _write(File target, Uint8List bytes) async {
    final next = File('${target.path}.${_serial++}.pending');
    try {
      await _dir.create(recursive: true);
      final out = Uint8List(bytes.length + 4);
      ByteData.sublistView(out).setUint32(0, await _checksum(bytes));
      out.setAll(4, bytes);
      await next.writeAsBytes(out);
      await next.rename(target.path);
      _added += out.length;
      if (_added >= PublicationCache.checkInterval) await _trim();
    } on FileSystemException {
      next.delete().ignore();
    }
  }

  // 连续预读大图会比当前页更新得更晚。清理前把目录和当前页算作
  // 最近使用，仍共用原有的 64 MiB 总额度，不为单本书另设缓存。
  ({String key, String original})? visibleImage;

  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // 可能仍在写入，或者已经被回收。
    }
  }

  Future<void> _trim() async {
    final added = _added;
    _added = 0;
    // 关书已交出目录。若调用方随后复用同一会话写入，先核实交接期间
    // 可能由外部补入的文件；正常新开书、关书均只提交本会话的增量。
    final recheck = _finished;
    _finished = false;
    await _touch(_file(source, -1));
    final image = visibleImage;
    if (image != null) await _touch(_file(image.key, 0));
    final path = root, id = book, epoch = PublicationCache.processEpoch;
    await Isolate.run(() {
      PublicationCache(path, id, 'cloud', epoch: epoch)
        ..recordWrite(added)
        ..trim(force: recheck);
    });
  }

  Future<void> finish() async {
    await Future.wait(_writes.toList());
    final image = visibleImage;
    if (image != null) {
      final target = _file(image.key, 0);
      // 长距离回翻时，当前页可能只剩阅读会话里的原图。关书前用本机文件补回，
      // 不发网盘请求，也不为已保留的图片重复读写。
      try {
        if (!await target.exists() && await _file(source, -1).exists()) {
          await _write(target, await File(image.original).readAsBytes());
        }
      } on FileSystemException {
        // 清理中的临时文件不影响关书。
      }
    }
    if (_added > 0) await _trim();
    _finished = true;
  }
}
