import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../../platform/channels/backup_documents.dart';
import 'github_releases.dart';
import 'update_packages.dart';

extension PackageExport on VerifiedPackage {
  Future<bool> export(BackupDocuments documents) async {
    final mime = switch (p.extension(asset.name).toLowerCase()) {
      '.apk' => 'application/vnd.android.package-archive',
      '.zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
    final output = await documents.create(asset.name, mime);
    if (output == null) return false;
    try {
      await documents.open(output);
      final source = await file.open();
      try {
        var remaining = asset.size;
        while (remaining > 0) {
          final bytes = await source.read(math.min(1024 * 1024, remaining));
          if (bytes.isEmpty) throw const UpdateFailure('安装包不完整，请重新下载');
          await documents.write(bytes);
          remaining -= bytes.length;
        }
      } finally {
        await source.close();
      }
      await documents.finish();
      return true;
    } catch (_) {
      var removed = false;
      try {
        removed = await documents.abort(output);
      } catch (_) {
        /* 提供方可能已经关闭文档。 */
      }
      throw UpdateFailure(
        removed ? '导出失败，请检查目录和剩余空间' : '导出失败，请检查目标目录中是否有不完整的文件',
      );
    }
  }
}
