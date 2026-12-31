import 'dart:async';

import 'package:characters/characters.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/book_group_providers.dart';
import '../../../../app/di/local_book_files_provider.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../data/services/folder_book_scan.dart';
import '../../../../platform/channels/windows_document_platform.dart';
import 'import_view_model.dart';

class FolderImportModel extends ChangeNotifier {
  FolderImportModel(this.ref, this.folders, this.singles, this.roots);
  final WidgetRef ref;
  final List<String> folders, singles, roots;
  bool recursive = true, grouped = true, scanning = false, ready = false;
  String? error;
  FolderBookScan? scan;
  Completer<bool>? pause;
  final names = <String, String>{};
  List<String> paths = [];
  Set<String> existing = {};
  String _private = '';
  bool _disposed = false;

  static Future<List<String>> pick(WidgetRef ref) async {
    final platform =
        ref.read(documentPlatformProvider) as WindowsDocumentPlatform;
    return platform.pickBookFolders();
  }

  String? validate(String name) {
    if (name.isEmpty || name.characters.length > 40) return '分组名称需要 1～40 个字';
    if (name == _private || const ['全部', '在读', '已读', '未分组'].contains(name)) {
      return '请换一个分组名称';
    }
    return null;
  }

  int get newCount => grouped
      ? names.values.where((n) => !existing.contains(n)).toSet().length
      : 0;

  void change(String path, String? name) {
    if (name == null) {
      names.remove(path);
    } else {
      names[path] = name;
    }
    notifyListeners();
  }

  Future<void> start() async {
    if (scanning) return;
    scanning = true;
    error = null;
    notifyListeners();
    try {
      if (roots.isNotEmpty &&
          !await ref.read(localBookFilesProvider).hasAccess()) {
        throw StateError('文件访问权限已关闭');
      }
      if (_disposed) return;
      final library = await ref.read(libraryBooksProvider.future);
      if (_disposed) return;
      final current = scan = FolderBookScan(
        recursive: recursive,
        storageRoots: roots,
        excluded: {
          for (final b in library) b.sourceHash,
          for (final i in ref.read(importProvider).items)
            if (!i.stage.isFinished) i.key,
        },
      );
      final clock = Stopwatch()..start();
      await for (final _ in current.scan(folders, singles)) {
        if (_disposed) return;
        if (current.needsConfirmation) {
          pause = Completer<bool>();
          notifyListeners();
          if (!await pause!.future) return;
          pause = null;
          notifyListeners();
        } else if (clock.elapsedMilliseconds >= 100) {
          notifyListeners();
          clock.reset();
        }
      }
      if (_disposed) return;
      if (current.books.isEmpty) {
        error = '没有可导入的书籍';
        return;
      }
      final repository = ref.read(bookGroupRepositoryProvider);
      existing = {
        for (final group in await repository.load())
          if (!group.isPrivate) group.name,
      };
      _private = (await repository.privateGroup()).name;
      paths = current.counts.keys.toList();
      for (final path in paths) {
        final name = p.basename(path).trim();
        if (validate(name) == null) names[path] = name;
      }
      ready = true;
    } catch (e, s) {
      AppErrors.report(e, s, operation: '扫描导入文件夹失败');
      error = '无法扫描，请检查目录和文件访问权限';
    } finally {
      scanning = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> submit() async {
    if (!ready || _disposed) return false;
    if (roots.isNotEmpty &&
        !await ref.read(localBookFilesProvider).hasAccess()) {
      error = '文件访问权限已关闭';
      if (!_disposed) notifyListeners();
      return false;
    }
    if (_disposed) return false;
    if (ref.read(importProvider).folderProgress != null) {
      error = '请等待本次文件夹导入完成';
      notifyListeners();
      return false;
    }
    unawaited(
      ref
          .read(importProvider.notifier)
          .enqueueFolders(scan!.books, grouped ? names : const {}),
    );
    return true;
  }

  void stop() {
    scan?.cancelled = true;
    if (pause?.isCompleted == false) pause!.complete(false);
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
