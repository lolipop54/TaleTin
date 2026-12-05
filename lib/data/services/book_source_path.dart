import 'dart:io';

import 'package:path/path.dart' as p;

/// 新书仅保存路径记录；没有原路径的旧书继续使用原有私有副本。
String bookSourcePath(String directory, String extension) {
  final reference = File(p.join(directory, 'source.path'));
  return reference.existsSync()
      ? reference.readAsStringSync()
      : p.join(directory, 'source.$extension');
}

/// 没有正文索引的旧书可能仍使用私有 source.mobi／source.azw3。
String? legacyKindleSourcePath(String directory) {
  final reference = File(p.join(directory, 'source.path'));
  if (reference.existsSync()) {
    final path = reference.readAsStringSync();
    final extension = p.extension(path).toLowerCase();
    return extension == '.mobi' || extension == '.azw3' ? path : null;
  }
  final mobi = p.join(directory, 'source.mobi');
  if (File(mobi).existsSync()) return mobi;
  final azw3 = p.join(directory, 'source.azw3');
  return File(azw3).existsSync() ? azw3 : null;
}
