import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/io/publication_cache_path.dart';
import '../../engine/parsers/epub/epub_archive.dart';
import '../../engine/parsers/epub/publication_svg.dart';
import 'book_source_path.dart';
import 'publication_cache.dart';

/// 旧版逐章 JSON 的 SVG 在 res/，其位图可能只在 EPUB 或 MOBI 展开目录里。
/// 在正文后台任务内为当前章补齐绘图文件，原书和可备份的旧资源保持原样。
Future<Map<String, String>> prepareLegacyPublicationSvgs(
  PublicationCache store,
  String directory,
  String bookDirectory,
  String chapterId,
  List<String> resources,
) async {
  final paths = <String, String>{};
  EpubArchive? archive;
  final publication = Directory(p.join(directory, 'publication'));
  final source = File(bookSourcePath(bookDirectory, 'epub'));
  await store.beginPreparation();
  try {
    for (final resource in resources) {
      final entry = resource.substring(4);
      if (normalizeEntryPath(entry) != entry) continue;
      final file = store.file(PublicationCache.readerAsset(entry));
      if (!file.existsSync()) {
        final original = File(
          p.join(directory, 'res', publicationCachePath(entry)),
        );
        if (!original.existsSync()) continue;
        final raw = original.readAsBytesSync();
        final bytes = preparePublicationSvg(entry, raw, (path) {
          final local = File(
            p.join(directory, 'res', publicationCachePath(path)),
          );
          if (local.existsSync()) return local.readAsBytesSync();
          if (publication.existsSync()) {
            archive ??= EpubArchive.directory(publication.path);
          } else if (p.extension(source.path).toLowerCase() == '.epub' &&
              source.existsSync()) {
            archive ??= EpubArchive.open(source.path);
          }
          return archive?.contains(path) == true
              ? archive!.readBytes(path)
              : null;
        });
        // 原件本来就可绘制，或原书暂时不可读时，沿用原件；下次可再补图。
        if (identical(raw, bytes)) continue;
        store.write(file, bytes);
      }
      paths[resource] = file.path;
    }
    store.pin(chapterId, paths.values.map(File.new));
    return paths;
  } finally {
    archive?.close();
    store.endPreparation();
  }
}
