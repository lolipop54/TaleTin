import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import '../../domain/models/backup_operation.dart';
import '../../platform/channels/backup_documents.dart';
import '../../domain/models/backup_manifest.dart';
import 'backup_snapshot.dart';
import 'backup_book_filter.dart';
import 'backup_worker.dart';
import 'backup_zip_writer.dart';

/// 先在私有目录完成打包，再写到用户选择的位置，成功必须等提供方关闭文件。
class BackupExportService {
  BackupExportService(this.documents, this.availableBytes);
  final BackupDocuments documents;
  final Future<int> Function(String) availableBytes;

  Future<File> pack(
    BackupSnapshot snapshot,
    BackupOperation operation, {
    bool ordinaryOnly = false,
  }) async {
    operation.check();
    if (!ordinaryOnly && !(await snapshot.exportScope()).hasOnline) {
      return _pack(snapshot, snapshot.directory, snapshot.manifest, operation);
    }
    final work = snapshot.directory.parent;
    final size = snapshot.manifest.files
        .firstWhere((e) => e.path == 'database/reader.sqlite')
        .size;
    if (await availableBytes(work.path) < size * 3 + 32 * 1024 * 1024) {
      throw const FileSystemException('空间不足，无法筛选备份书籍');
    }
    final temp = await work.createTemp('filtered-');
    try {
      // 清单不能放到自动快照列表能识别的位置。
      final metadata = Directory('${temp.path}/filtered');
      final manifest = await filteredBackup(
        snapshot.directory,
        snapshot.manifest,
        metadata,
        operation,
        ordinaryOnly: ordinaryOnly,
      );
      return await _pack(snapshot, metadata, manifest, operation);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<File> _pack(
    BackupSnapshot snapshot,
    Directory metadata,
    BackupManifest manifest,
    BackupOperation operation,
  ) async {
    final root = snapshot.directory.path;
    final header = metadata.path;
    final output = File('$root.zip');
    final total = manifest.totalBytes;
    final largest = manifest.files.fold(0, (a, b) => a > b.size ? a : b.size);
    final overhead = manifest.files.fold(
      0,
      (a, b) => a + b.path.length * 8 + 256,
    );
    if (await availableBytes(snapshot.directory.parent.path) <
        ((total + largest) * 1.002).ceil() + overhead + 64 * 1024 * 1024) {
      throw const FileSystemException('空间不足，无法打包完整备份');
    }
    final paths = ['manifest.json', ...manifest.files.map((f) => f.path)];
    final outputPath = output.path;
    try {
      await runBackupWorker(snapshot.directory.parent, operation, (
        progress,
        cancel,
      ) async {
        final encoder = ZipFileEncoder();
        encoder.create(outputPath);
        var done = 0;
        try {
          for (final path in paths) {
            checkBackupWorker(cancel);
            // 仅清单和数据库可能来自普通书籍副本，其余按过滤后的清单读取。
            final base =
                path == 'manifest.json' || path == 'database/reader.sqlite'
                ? header
                : root;
            final file = File('$base/$path');
            await addBackupFile(encoder, file, path, cancel, (bytes) {
              progress.send(['打包备份', done += bytes, total]);
            });
          }
        } finally {
          await encoder.close();
        }
        checkBackupWorker(cancel);
      });
      operation.check();
      return output;
    } catch (_) {
      if (await output.exists()) await output.delete();
      rethrow;
    }
  }

  Future<void> write(File file, String uri, BackupOperation operation) async {
    try {
      await documents.open(uri);
      final total = await file.length();
      var done = 0;
      await for (final bytes in file.openRead()) {
        operation.report('写入所选位置', done, total);
        await documents.write(Uint8List.fromList(bytes));
        done += bytes.length;
      }
      operation.check();
      await documents.finish();
      operation.onProgress?.call('备份已保存', total, total);
    } catch (error) {
      var removed = false;
      try {
        removed = await documents.abort(uri);
      } catch (_) {
        /* 下方报告残留。 */
      }
      if (!removed) throw FileSystemException('$error；未完整文件未能删除，请手动删除', uri);
      rethrow;
    }
  }
}
