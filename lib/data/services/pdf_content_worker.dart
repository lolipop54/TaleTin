part of 'chapter_content_worker.dart';

/// PDFium仍由界面持有；本类只在正文worker内处理索引、JSON和文件缓存。
/// 从start到finish/abort一直保护整书目录，原生补图期间其他worker也不能回收它。
class _PdfContentCache {
  _PdfContentCache(this.library, this.cache, this.epoch);
  final String library, epoch;
  final String? cache;
  final _readers = <String, IndexedChapterReader>{};
  final _preparing = <String, IndexedChapterReader>{};

  IndexedChapterReader _reader(String bookId, Chapter chapter) {
    final directory = p.dirname(chapter.contentPath);
    final readerKey = '$bookId/$directory';
    final reader =
        _readers.remove(readerKey) ??
        IndexedChapterReader.open(
          p.join(library, bookId),
          p.join(library, bookId, directory),
          cacheRoot: cache,
          cacheEpoch: epoch,
        );
    _readers[readerKey] = reader;
    return reader;
  }

  Future<void> _trimReaders(IndexedChapterReader current) async {
    while (_readers.length > 2) {
      final idle = _readers.keys
          .where(
            (k) =>
                !_preparing.containsValue(_readers[k]) &&
                !_readers[k]!.cache!.hasReadingChapters &&
                _readers[k] != current,
          )
          .firstOrNull;
      if (idle == null) break;
      await _readers.remove(idle)!.close();
    }
  }

  Future<Object?> run((String, Object?) command) async {
    final (operation, argument) = command;
    if (operation == 'scan-image') {
      final (bookId, chapter, width, png) =
          argument as (String, Chapter, int, Uint8List);
      final reader = _reader(bookId, chapter);
      final store = reader.cache!;
      await store.beginPreparation();
      try {
        final path = 'assets/pdf/p${chapter.ordinal}-b1.png.screen-$width.png';
        store.write(store.file(path), png, retainUntilPinned: false);
      } finally {
        store.endPreparation();
      }
      return null;
    }
    if (operation == 'ratios') {
      final (bookId, chapters) = argument as (String, List<Chapter>);
      final reader = _reader(bookId, chapters.first);
      await reader.verifySource();
      final store = reader.cache!;
      final file = store.file('pdf-page-ratios.json');
      if (file.existsSync()) {
        try {
          final values = jsonDecode(file.readAsStringSync());
          if (values is List &&
              values.length == chapters.length &&
              values.every((v) => v is num && v.isFinite && v > 0)) {
            return [for (final v in values) (v as num).toDouble()];
          }
        } on FormatException {
          // 缓存可从导入时保存的精确宽高重建。
        } on FileSystemException {
          // 另一阅读窗口刚回收缓存。
        }
      }
      final ratios = <double>[];
      for (final chapter in chapters) {
        final data = jsonDecode(
          File(p.join(library, bookId, chapter.contentPath)).readAsStringSync(),
        );
        final info = data['pdfPage'];
        // 老书如果只保存了定位信息，交给原生文档取得真实页高。
        if (info case {'width': final num w, 'height': final num h}
            when w > 0 && h > 0) {
          ratios.add(h / w);
        } else {
          return null;
        }
      }
      await store.beginPreparation();
      try {
        store.write(
          file,
          utf8.encode(jsonEncode(ratios)),
          retainUntilPinned: false,
        );
      } on FileSystemException {
        // 即使磁盘缓存无法写入，本次仍能使用真实页高。
      } finally {
        store.endPreparation();
      }
      return ratios;
    }
    if (operation == 'thumbnail') {
      final (bookId, page, width, bytes) =
          argument as (String, Chapter, int, Uint8List?);
      return _thumbnail(bookId, page, width, bytes);
    }
    if (operation == 'retain') {
      final (bookId, owner, chapters) =
          argument as (String, String, List<Chapter>);
      final groups = <IndexedChapterReader, List<String>>{};
      for (final chapter in chapters) {
        groups.putIfAbsent(_reader(bookId, chapter), () => []).add(chapter.id);
      }
      for (final entry in _readers.entries) {
        if (entry.key.startsWith('$bookId/')) {
          // 直接替换，不能先释放再登记，否则LRU可能在间隙丢掉仍需要的章节。
          entry.value.cache!.retainReadingChapters(
            owner,
            groups[entry.value] ?? const [],
          );
        }
      }
      return null;
    }
    if (operation == 'start') {
      final (key, bookId, chapter) = argument as (String, String, Chapter);
      final reader = _reader(bookId, chapter);
      await _trimReaders(reader);
      await reader.cache!.beginPreparation();
      _preparing[key] = reader;
      try {
        await reader.verifySource();
        final file = reader.cache!.file('chapters/${chapter.id}.json');
        return file.existsSync()
            ? ChapterContent.fromJson(
                (jsonDecode(file.readAsStringSync()) as Map)
                    .cast<String, Object?>(),
              )
            : await reader.read(chapter, (_, _) async => '', textOnly: true);
      } catch (_) {
        _end(key);
        rethrow;
      }
    }
    if (operation == 'missing') {
      final (key, content) = argument as (String, ChapterContent);
      final store = _preparing[key]!.cache!;
      return [
        for (final block in content.blocks)
          if (block.resourcePath case final path?)
            if (!store.file(p.join('assets', path.substring(4))).existsSync())
              (
                path,
                (1600 * content.pdfPage!.blocks[block.id]![2]).round().clamp(
                  200,
                  1600,
                ),
                content.pdfPage!.blocks[block.id]!,
              ),
      ];
    }
    if (operation == 'image') {
      final (key, path, bytes) = argument as (String, String, Uint8List);
      final store = _preparing[key]!.cache!;
      store.write(store.file(p.join('assets', path.substring(4))), bytes);
    } else if (operation == 'finish') {
      final (key, content) = argument as (String, ChapterContent);
      final store = _preparing[key]!.cache!;
      try {
        final file = store.file('chapters/${content.chapterId}.json');
        store.write(file, content.encode());
        store.pin(content.chapterId, [
          file,
          for (final block in content.blocks)
            if (block.resourcePath case final path?)
              store.file(p.join('assets', path.substring(4))),
        ]);
      } finally {
        _end(key);
      }
    } else if (operation == 'abort') {
      _end(argument as String);
    }
    return null;
  }

  Future<Uint8List?> _thumbnail(
    String bookId,
    Chapter page,
    int width,
    Uint8List? bytes,
  ) async {
    final reader = _reader(bookId, page);
    await _trimReaders(reader);
    await reader.verifySource();
    final store = reader.cache!;
    final folder = reader.index.isImageArchive
        ? 'picture_thumbnails'
        : 'pdf_thumbnails';
    final file = store.file('$folder/${page.ordinal}-$width.png');
    try {
      if (bytes == null) {
        return file.existsSync() ? file.readAsBytesSync() : null;
      }
      await store.beginPreparation();
      try {
        store.write(file, bytes, retainUntilPinned: false);
      } finally {
        store.endPreparation();
      }
    } on FileSystemException {
      // 缓存被回收或磁盘写不进去时，已渲染的缩略图仍可以显示。
    }
    return null;
  }

  void _end(String key) => _preparing.remove(key)?.cache!.endPreparation();

  Future<void> close(String? bookId) async {
    for (final key in _readers.keys.toList()) {
      if (bookId == null || key.startsWith('$bookId/')) {
        await _readers.remove(key)!.close();
      }
    }
  }
}
