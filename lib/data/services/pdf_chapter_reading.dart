part of '../repositories/file_chapter_content_repository.dart';

/// 原生句柄只在原有PDFium队列使用；文件和JSON由正文worker持有。
extension _PdfChapterReading on FileChapterContentRepository {
  Future<Set<int>> _scanOrdinals(String bookId, List<Chapter> chapters) async {
    final manifest = await _manifest(
      p.dirname(chapterAbsolutePath(bookId, chapters.first)),
    );
    final images = manifest?.sourceIndex?.images;
    // 导入器给单张图片计一个位置，文字段至少有一个字加一个分隔位置。
    return {
      for (final c in chapters)
        if (c.textLength == 1 &&
            images?.containsKey('pdf/p${c.ordinal}-b1.png') == true)
          c.ordinal,
    };
  }

  Future<ChapterContent> _pdfLayoutChapter(String bookId, Chapter page) async {
    final body = await chapter(bookId, page, textOnly: true);
    if (body.pdfPage?.pendingPictures != true) return body;
    // 配对只需知道图的位置和大小。只有正文确定要显示这页时才生成文件。
    return preparePdfPagePictures(await _pdfFile(bookId), body);
  }

  Future<ChapterContent> _scanForDisplay(String bookId, Chapter page) async {
    if (!await _indexed(bookId, page)) return _chapter(bookId, page, false);
    final body = await (await _contentWorker()).chapter(
      bookId,
      page,
      textOnly: true,
    );
    final block = body.pdfScanImage;
    if (block != null && block.resourcePath == 'res/pdf/p${page.ordinal}-b1.png') {
      final version = int.parse(p.basename(p.dirname(page.contentPath)));
      _scanResources[(bookId, version, block.resourcePath!)] = page;
      return body;
    }
    return _pdfChapter(bookId, page);
  }

  Future<(int, int, Uint8List)> _scanPixels(
    String bookId,
    Chapter page,
    int width,
  ) async {
    final data = await (await _pdfFile(bookId)).raster(page.ordinal, width);
    // 像素可立即交给画布。额外的磁盘缓存最多同时编两张，连续远跳时优先服务屏幕。
    if (!_closed && !_changing.contains(bookId) && _scanWrites < 2) {
      _scanWrites++;
      unawaited(
        _read(bookId, () async {
          try {
            final png = await PdfFile.encode(data);
            await (await _contentWorker()).pdf('scan-image', (
              bookId,
              page,
              width,
              png,
            ));
          } catch (error, stack) {
            AppErrors.report(
              error,
              stack,
              operation: '保存PDF正文图片缓存',
              notify: false,
            );
          } finally {
            _scanWrites--;
          }
        }),
      );
    }
    return data;
  }

  Future<void> _retainPdfChapters(
    String bookId,
    Object owner,
    List<Chapter> chapters,
  ) async {
    if (chapters.isEmpty && (_closed || _changing.contains(bookId))) return;
    await _read(bookId, () async {
      // 空窗口只释放已有worker，不为退出阅读新建后台任务。
      if (chapters.isEmpty && _worker == null) return;
      if (chapters.isNotEmpty &&
          (!await _indexed(bookId, chapters.first) ||
              !_pdfBooks.contains(bookId))) {
        return;
      }
      await (await _contentWorker()).pdf('retain', (
        bookId,
        identityHashCode(owner).toString(),
        chapters,
      ));
    });
  }

  Future<PdfFile> _pdfFile(String bookId) async {
    final file =
        _pdfReaders.remove(bookId) ??
        PdfFile.openForReading(
          bookSourcePath(p.join(libraryRoot, bookId), 'pdf'),
        );
    _pdfReaders[bookId] = file;
    while (_pdfReaders.length > 2) {
      final idle = _pdfReaders.keys
          .where(
            (id) =>
                id != bookId &&
                !_pending.containsKey(id) &&
                !_pendingChapters.keys.any((key) => key.startsWith('$id/')),
          )
          .firstOrNull;
      if (idle == null) break;
      await _closePdfReaders(idle);
    }
    try {
      return await file;
    } catch (_) {
      if (identical(_pdfReaders[bookId], file)) _pdfReaders.remove(bookId);
      rethrow;
    }
  }

  Future<ChapterContent> _pdfChapter(String bookId, Chapter chapter) async {
    final worker = await _contentWorker();
    final key = '$bookId/${chapter.id}';
    var content =
        await worker.pdf('start', (key, bookId, chapter)) as ChapterContent;
    try {
      if (content.pdfPage!.pendingPictures) {
        content = await preparePdfPagePictures(await _pdfFile(bookId), content);
      }
      final missing = await worker.pdf('missing', (
        key,
        content,
      )) as List<(String, int, List<double>)>;
      for (final (path, width, box) in missing) {
        final pdf = await _pdfFile(bookId);
        final bytes = await pdf.render(content.pdfPage!.index, width, box: box);
        await worker.pdf('image', (key, path, bytes));
      }
      // 文件、图片及保护记录一起就绪才交付，不能提前显示缺图的正文。
      await worker.pdf('finish', (key, content));
      _chapters[key] = content;
      while (_chapters.length > cacheCapacity) {
        _chapters.remove(_chapters.keys.first);
      }
      return content;
    } finally {
      await worker.pdf('abort', key);
    }
  }

  Future<void> _closePdfReaders(String? bookId) async {
    for (final key in _pdfReaders.keys.toList()) {
      if (bookId == null || key == bookId) {
        final closing = _pdfReaders
            .remove(key)!
            .then(
              (pdf) => pdf.close(),
              // 打开失败已由申请方处理，此处没有待释放的文档。
              onError: (Object _) {},
            );
        _pdfClosings.add(closing);
        try {
          await closing;
        } finally {
          _pdfClosings.remove(closing);
        }
      }
    }
  }
}
