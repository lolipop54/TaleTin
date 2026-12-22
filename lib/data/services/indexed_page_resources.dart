part of 'indexed_chapter_reader.dart';

/// 图片书与 PDF 的单页资源都按需写入同一套可回收缓存。
extension _IndexedPageResources on IndexedChapterReader {
  Future<void> _preparePageResources(
    ChapterContent content,
    PublicationCache store,
  ) async {
    if (index.isImageArchive) {
      // 仅把正在使用的原始图像放进可回收缓存。单页损坏保留页号，由阅读器显示缺图并允许翻过。
      final id = content.chapterId;
      final target = store.file(PublicationCache.readerAsset(pictureAsset(id)));
      if (!target.existsSync() &&
          content.displaySourceJson?['damaged'] != true) {
        final zip = _pictures ??= ImageArchiveEntries(source.path);
        try {
          store.write(target, zip.read(index.chapters[id]!.first as String));
        } on FileSystemException {
          rethrow;
        } catch (_) {
          // CRC 或数据异常只影响本页，不写入伪造的原图。
          return;
        }
      }
      store.pin(id, [target]);
      store.trim();
      return;
    }
    if (index.format == 'pdf') {
      final files = <File>[];
      for (final block in content.blocks) {
        final path = block.resourcePath;
        if (path == null) continue;
        final target = store.file(p.join('assets', path.substring(4)));
        if (!target.existsSync()) {
          final pdf = await (_pdf ??= PdfFile.open(source.path));
          final info = content.pdfPage!;
          final box = info.blocks[block.id]!;
          // 限制单张图片像素量，长页面不因极端宽高比占满内存。
          final width = (1600 * box[2]).round().clamp(200, 1600);
          store.write(target, await pdf.render(info.index, width, box: box));
        }
        files.add(target);
      }
      store.pin(content.chapterId, files);
      store.trim();
      return;
    }
  }
}
