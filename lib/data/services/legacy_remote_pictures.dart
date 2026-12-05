import 'dart:io';

import 'package:direct_read_rust/direct_read_rust.dart';

import '../../core/io/remote_picture.dart';
import '../../engine/parsers/epub/epub_archive.dart';

/// 旧索引曾跳过外链，直接复用会让正文块号与书签错位。只有含这类图片的 EPUB
/// 需要走原有的原子重解析与位置迁移流程。普通书保存一次仅针对当前摘要的检查结果。
bool legacyHasRemotePictures(
  String source,
  Iterable<dynamic> chapters,
  File checked,
) {
  if (checked.existsSync() || !File(source).existsSync()) return false;
  final archive = EpubArchive.open(source);
  try {
    for (final chapter in chapters) {
      if (chapter is! List || chapter.isEmpty || chapter.first is! String) {
        continue;
      }
      final path = chapter.first as String;
      archive.resetTotalBudget();
      final text = archive.readText(path);
      if (!text.contains(RegExp('https:|&#', caseSensitive: false))) continue;
      final html = NativeHtml(text);
      try {
        if ((html.references['images'] as List).whereType<String>().any(
          (s) => RemotePicture.address(s) != null,
        )) {
          return true;
        }
      } finally {
        html.close();
      }
    }
    checked.parent.createSync(recursive: true);
    checked.writeAsStringSync('');
    return false;
  } finally {
    archive.close();
  }
}
