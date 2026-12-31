/// [ImportStorage] 的本地文件实现。
///
/// 目录布局（设计文档第 5 节）：
/// - `files/library/<bookId>/source.<ext>`
/// - `files/library/<bookId>/content/<版本>/`
/// - `cache/import/<jobId>/` 导入暂存，提交或失败后删除
library;

import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/errors/import_error.dart';
import '../../domain/services/import_storage.dart';
import '../../domain/models/book_document.dart';
import '../../platform/channels/windows_file_path.dart';
import 'remove_redundant_txt_copy.dart' as txt_cleanup;

/// Windows 上刚写完的正文目录可能仍被短暂占用。只重试同卷重命名，
/// 不重复解析或写数据库。目标已出现时不能覆盖它，持续失败仍保留原错误。
Future<void> renameWindowsImportDirectory(Directory source, String to) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await source.rename(to);
      return;
    } on FileSystemException catch (error) {
      // 拒绝访问、共享冲突、锁冲突。五次等待合计最多 620 毫秒。
      if (attempt >= 5 ||
          !const {5, 32, 33}.contains(error.osError?.errorCode)) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 20 << attempt));
      if (await FileSystemEntity.type(to, followLinks: false) !=
          FileSystemEntityType.notFound) {
        rethrow;
      }
    }
  }
}

class FileImportStorage implements ImportStorage {
  FileImportStorage({Directory? libraryRoot, Directory? cacheRoot})
    : _libraryOverride = libraryRoot,
      _cacheOverride = cacheRoot;

  final Directory? _libraryOverride;
  final Directory? _cacheOverride;

  Directory? _libraryRoot;
  Directory? _stagingRoot;

  /// `files/library`
  Future<Directory> libraryRoot() async {
    final cached = _libraryRoot;
    if (cached != null) return cached;
    final base = _libraryOverride ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'library'));
    await dir.create(recursive: true);
    return _libraryRoot = dir;
  }

  /// `cache/import`
  Future<Directory> stagingRoot() async {
    final cached = _stagingRoot;
    if (cached != null) return cached;
    final base = _cacheOverride ?? await getApplicationCacheDirectory();
    final dir = Directory(p.join(base.path, 'import'));
    await dir.create(recursive: true);
    return _stagingRoot = dir;
  }

  @override
  Future<String> bookDirectoryPath(String bookId) async {
    final root = await libraryRoot();
    return p.join(root.path, bookId);
  }

  @override
  Future<int> removeRedundantTxtCopy(
    String bookId,
    int contentVersion,
    List<Chapter> chapters,
  ) async {
    final directory = await bookDirectoryPath(bookId);
    return Isolate.run(
      () => txt_cleanup.removeRedundantTxtCopy(
        directory,
        contentVersion,
        chapters,
      ),
    );
  }

  @override
  Future<int> directorySize(String path) async {
    final roots = await _bookDirectories(path);
    return Isolate.run(
      () => roots.fold<int>(0, (size, dir) => size + _directorySize(dir)),
    );
  }

  /// 预估和实删共用边界。只扩展书库直属目录，不扩展中转目录或跟随缓存链接。
  Future<List<String>> _bookDirectories(String path) async {
    final root = await libraryRoot();
    final id = p.basename(path);
    if (!p.equals(p.dirname(path), root.path) ||
        id.startsWith('.') ||
        id.isEmpty) {
      return [path];
    }
    final cache = _cacheOverride ?? await getApplicationCacheDirectory();
    final dirs = <String>[];
    for (final name in [
      'remote-pictures',
      'reading',
      'original',
      'mobi',
      'toc-progress',
    ]) {
      final parent = p.join(cache.path, name);
      if (await FileSystemEntity.type(parent, followLinks: false) ==
          FileSystemEntityType.directory) {
        dirs.add(p.join(parent, name == 'toc-progress' ? '$id.json' : id));
      }
    }
    return [...dirs, path];
  }

  static int _directorySize(String path) {
    // 便携书库的根路径可能很短，但下面的书籍 ID、内容摘要和章节路径会超过 260 字符。
    if (Platform.isWindows) path = windowsLongPath(p.absolute(path));
    final dir = Directory(path);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.file) return File(path).lengthSync();
    if (type != FileSystemEntityType.directory) {
      return 0;
    }
    var total = 0;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        total += entity.lengthSync();
      } on FileSystemException {
        // 统计失败不影响删除：按 0 计
      }
    }
    return total;
  }

  @override
  Future<StorageDeletion> deleteRecursivelyWithSize(String path) async {
    final roots = await _bookDirectories(path);
    return Isolate.run(() {
      var bytes = 0;
      for (final dir in roots) {
        final result = _deleteAndCount(dir);
        bytes += result.freedBytes;
        if (result.failed) {
          return StorageDeletion(freedBytes: bytes, failed: true);
        }
      }
      return StorageDeletion(freedBytes: bytes, failed: false);
    });
  }

  @override
  Future<String> bookDirectory(String bookId) async {
    final root = await libraryRoot();
    final dir = Directory(p.join(root.path, bookId));
    await dir.create(recursive: true);
    return dir.path;
  }

  @override
  Future<String> stagingDirectory(String jobId) async {
    final root = await stagingRoot();
    final dir = Directory(p.join(root.path, jobId));
    await dir.create(recursive: true);
    return dir.path;
  }

  @override
  Future<void> ensureDirectory(String path) =>
      Directory(path).create(recursive: true);

  /// 分块写入平台文档流；去重由来源路径负责，不计算内容摘要。
  ///
  /// 单个哈希器贯穿整个文件，避免大文件整本进内存。
  @override
  Future<CopiedFile> copyStream({
    required String targetPath,
    required Future<List<int>?> Function() readChunk,
    required void Function(int copiedBytes) onProgress,
    required bool Function() isCancelled,
  }) async {
    final file = File(targetPath);
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.writeOnly);
    var total = 0;
    try {
      while (true) {
        if (isCancelled()) {
          throw const ImportFailure(ImportErrorCode.cancelled);
        }
        final chunk = await readChunk();
        if (chunk == null || chunk.isEmpty) break;
        await handle.writeFrom(chunk);
        total += chunk.length;
        onProgress(total);
      }
    } finally {
      await handle.close();
    }
    return CopiedFile(
      byteCount: total,
      sha256Hex: '', // 保留旧接口字段；来源身份由导入入口按URI确定。
    );
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  /// 同卷重命名：要么完整出现，要么完全不存在，不产生半本可见书籍。
  @override
  Future<void> move({required String from, required String to}) async {
    final source = Directory(from);
    if (!await source.exists()) {
      // 源也可能是文件（当前流水线只移动目录）
      await File(from).rename(to);
      return;
    }
    if (Platform.isWindows) {
      await renameWindowsImportDirectory(source, to);
    } else {
      await source.rename(to);
    }
  }

  @override
  Future<void> deleteRecursively(String path) async {
    final dir = Directory(path);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
      return;
    }
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<int> cleanupStaging({required Iterable<String> keepJobIds}) async {
    final root = await stagingRoot();
    final keep = keepJobIds.toSet();
    var removed = 0;
    if (!await root.exists()) return 0;
    await for (final entity in root.list()) {
      final name = p.basename(entity.path);
      if (keep.contains(name)) continue;
      if (entity is Directory) {
        await entity.delete(recursive: true);
        removed++;
      }
    }
    return removed;
  }
}

// Only the supplied private book tree is visited. Links are removed as links,
// never followed to a shared-storage source. Work runs outside the UI isolate.
StorageDeletion _deleteAndCount(String path) {
  var freed = 0;
  var failed = false;
  // 目录列举已经区分了普通文件和链接。文件不再逐个重复查询类型。
  // 单独传入的根和递归进入的目录仍在进入前检查，始终不跟随链接。
  void remove(String current, {bool regularFile = false}) {
    try {
      final type = regularFile
          ? FileSystemEntityType.file
          : FileSystemEntity.typeSync(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) return;
      if (type == FileSystemEntityType.link) {
        Link(current).deleteSync();
      } else if (type == FileSystemEntityType.directory) {
        for (final child in Directory(current).listSync(followLinks: false)) {
          remove(child.path, regularFile: child is File);
        }
        Directory(current).deleteSync();
      } else {
        final file = File(current);
        final bytes = file.lengthSync();
        file.deleteSync();
        freed += bytes;
      }
    } on FileSystemException {
      failed = true;
    }
  }

  // 从递归入口就使用扩展路径，让列举、取大小和删除使用同一条路径。
  remove(Platform.isWindows ? windowsLongPath(p.absolute(path)) : path);
  return StorageDeletion(freedBytes: freed, failed: failed);
}
