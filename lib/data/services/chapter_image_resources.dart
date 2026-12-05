part of '../repositories/file_chapter_content_repository.dart';

extension _ChapterImages on FileChapterContentRepository {
  Future<void> _prepareLegacySvgs(
    String bookId,
    Chapter chapter,
    ChapterContent content,
  ) async {
    if (chapter.href == null) return;
    final paths = chapterImageResources(content)
        .where(
          (path) =>
              path.startsWith('res/') && path.toLowerCase().endsWith('.svg'),
        )
        .toList();
    if (paths.isEmpty) return;
    final prepared = await (await _contentWorker()).legacySvgs(
      bookId,
      chapter,
      paths,
    );
    final version = p.basename(p.dirname(chapter.contentPath));
    final resolved = _legacySvgPaths['$bookId/$version'] ??= {};
    for (final path in paths) {
      if (!prepared.containsKey(path)) resolved.remove(path);
    }
    resolved.addAll(prepared);
  }

  String _imagePath(String bookId, int contentVersion, String resourcePath) {
    if (RemotePicture.isResource(resourcePath)) {
      return p.join(pictureCacheDir(PublicationCache.effectiveRoot(libraryRoot, cacheRoot), bookId, contentVersion),
          resourcePath.substring(RemotePicture.prefix.length));
    }
    final formula = MathTypesetting.resourceFile(resourcePath);
    if (formula != null) return formula;
    final key = '$bookId/$contentVersion';
    final store = _publicationResources[key];
    if (store != null &&
        resourcePath.startsWith('res/') &&
        (!store.$2.contains(resourcePath) ||
            resourcePath.toLowerCase().endsWith('.svg'))) {
      return p.join(
        store.$1,
        PublicationCache.readerAsset(resourcePath.substring(4)),
      );
    }
    if (store == null && resourcePath.toLowerCase().endsWith('.svg')) {
      final prepared = _legacySvgPaths[key]?[resourcePath];
      if (prepared != null) return prepared;
    }
    return p.join(
      libraryRoot,
      bookId,
      'content',
      '$contentVersion',
      resourcePath.startsWith('res/')
          ? 'res/${publicationCachePath(resourcePath.substring(4))}'
          : resourcePath,
    );
  }
}
