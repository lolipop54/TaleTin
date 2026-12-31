import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domain/services/document_platform.dart';
import '../../domain/services/local_book_files.dart';
import '../../domain/use_cases/import_books.dart';

/// 只遍历明确选择的目录。逐层持有目录流，暂停时不会预先收集后续路径。
class FolderBookScan {
  FolderBookScan({
    required this.recursive,
    required this.excluded,
    this.storageRoots = const [],
    this.fileLimit = 50000,
    this.directoryLimit = 5000,
    this.bookLimit = 2000,
    this.maxDepth = 64,
  });

  final bool recursive;
  final Set<String> excluded;
  final List<String> storageRoots;
  final int fileLimit, directoryLimit, bookLimit, maxDepth;
  final books = <PickedDocument>[];
  final counts = <String, int>{};
  int files = 0,
      directories = 0,
      skipped = 0,
      duplicates = 0,
      tooDeep = 0,
      oversized = 0,
      bytes = 0;
  int _nextFile = 0, _nextDir = 0, _nextBook = 0;
  bool cancelled = false;
  bool get needsConfirmation =>
      files >= _nextFile ||
      directories >= _nextDir ||
      books.length >= _nextBook;

  static bool isRoot(String path, {p.Context? paths}) {
    final ctx = paths ?? p.context;
    final normal = ctx.normalize(path);
    return !ctx.isAbsolute(normal) ||
        ctx.equals(normal, ctx.dirname(normal)) ||
        (ctx.style == p.Style.windows &&
            RegExp(r'^\\\\[^\\]+\\[^\\]+\\?$').hasMatch(normal));
  }

  bool _allowed(String path) {
    if (isRoot(path)) return false;
    if (storageRoots.isEmpty) return !Platform.isAndroid;
    return storageRoots.any(
      (root) =>
          p.isWithin(root, path) &&
          !['data', 'obb'].any((name) {
            final blocked = p.join(root, 'Android', name);
            return p.equals(blocked, path) || p.isWithin(blocked, path);
          }),
    );
  }

  /// 每次触发只推进已达到的阈值，避免刚确认文件数就漏掉独立的书籍数限制。
  void _advance() {
    if (files >= _nextFile) _nextFile += fileLimit;
    if (directories >= _nextDir) _nextDir += directoryLimit;
    if (books.length >= _nextBook) _nextBook += bookLimit;
  }

  Stream<void> scan(Iterable<String> folders, Iterable<String> singles) async* {
    _advance();
    final roots = p.PathSet();
    for (final raw in folders) {
      final path = p.normalize(raw);
      if (!_allowed(path)) {
        skipped++;
        continue;
      }
      roots.add(path);
    }
    // 只检查祖先，避免多选几千个同级目录时两两比较。
    bool covered(String path) {
      var parent = p.dirname(path);
      while (true) {
        if (roots.contains(parent)) return true;
        final next = p.dirname(parent);
        if (!recursive || next == parent) return false;
        parent = next;
      }
    }

    for (final root in roots.cast<String>()) {
      if (cancelled) return;
      if (recursive && covered(root)) continue;
      yield* _walk(root, 0);
    }
    for (final path in p.PathSet.of(singles).cast<String>()) {
      if (cancelled) return;
      if (!covered(path)) {
        if (!_allowed(path)) {
          skipped++;
          continue;
        }
        await _file(path);
        if (_report) {
          yield null;
          _advance();
        }
      }
    }
  }

  bool get _report => needsConfirmation || (files + directories) % 256 == 0;

  Stream<void> _walk(String path, int depth) async* {
    if (depth > maxDepth) {
      tooDeep++;
      return;
    }
    directories++;
    if (_report) {
      yield null;
      _advance();
    }
    if (cancelled) return;
    try {
      if (!_allowed(path) ||
          await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.directory) {
        skipped++;
        return;
      }
      await for (final child in Directory(path).list(followLinks: false)) {
        if (cancelled) return;
        if (child is Directory) {
          if (recursive) {
            yield* _walk(child.path, depth + 1);
          } else {
            directories++;
            if (_report) {
              yield null;
              _advance();
            }
          }
        } else {
          if (child is File) {
            await _file(child.path);
          } else {
            files++;
            skipped++;
          }
          if (_report) {
            yield null;
            _advance();
          }
        }
      }
    } on FileSystemException {
      skipped++;
    }
  }

  Future<void> _file(String path) async {
    files++;
    final ext = p.extension(path).toLowerCase();
    if (ext.isEmpty ||
        !LocalFilePurpose.books.extensions.contains(ext.substring(1))) {
      return;
    }
    final uri = Uri.file(path).toString();
    if (excluded.contains(uri)) {
      duplicates++;
      return;
    }
    try {
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.file) {
        skipped++;
        return;
      }
      if (stat.size > ImportBooksUseCase.maxSourceBytes) {
        oversized++;
        return;
      }
      books.add(
        PickedDocument(uri: uri, name: p.basename(path), sizeBytes: stat.size),
      );
      bytes += stat.size;
      counts.update(p.dirname(path), (n) => n + 1, ifAbsent: () => 1);
    } on FileSystemException {
      skipped++;
    }
  }
}
