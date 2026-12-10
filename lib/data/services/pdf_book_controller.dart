import 'dart:async';
import 'dart:typed_data';

import '../../core/diagnostics/reader_work_trace.dart';
import '../../domain/models/book.dart';
import '../../domain/models/book_document.dart';
import '../../domain/repositories/chapter_content_repository.dart';
import '../../engine/parsers/pdf/pdf_file.dart';
import 'book_source_path.dart';
import '../repositories/file_chapter_content_repository.dart';

/// 单书PDF句柄。先由正文仓库核验来源，再渲染；关闭等待在途任务释放原生资源。
class PdfBookController {
  PdfBookController._(this.book, this.chapters, this.contents, this.file);
  final Book book;
  final List<Chapter> chapters;
  final ChapterContentRepository contents;
  final PdfFile file;
  final _pending = <Future<void>>{};
  bool _closed = false;
  Future<void>? _closing;

  static Future<PdfBookController> open(
    Book book,
    List<Chapter> chapters,
    ChapterContentRepository contents,
    String directory,
  ) async => PdfBookController._(
    book,
    chapters,
    contents,
    contents is FileChapterContentRepository
        ? await contents.acquirePdf(book.id)
        : await PdfFile.openForReading(bookSourcePath(directory, 'pdf')),
  );

  late final Future<List<double>> pageRatios = _track(() async {
    final saved = await contents.pdfPageRatios(book.id, chapters);
    if (saved != null) return saved;
    return [for (var i = 0; i < chapters.length; i++) await _ratio(i)];
  });

  Future<double> _ratio(int index) async {
    final page = await file.pageAt(index);
    return page.height / page.width;
  }

  Future<ChapterContent> content(int index) =>
      contents.chapter(book.id, chapters[index], textOnly: true);

  Future<Uint8List> thumbnail(int index, int width) => _track(
    () => contents.pdfThumbnail(
      book.id,
      chapters[index],
      width,
      () => file.render(index, width),
    ),
  );

  Future<(int, int, Uint8List)> raster(int index, int width) =>
      _track(() async {
        // 缓存/句柄不能绕过源文件内容核验。
        await traceReaderWork('pdf.read_page_content', () => content(index));
        return file.raster(index, width);
      });

  Future<T> _track<T>(Future<T> Function() action) async {
    if (_closed) throw StateError('PDF阅读会话已关闭');
    final task = action();
    final done = task.then<void>((_) {}, onError: (Object _) {});
    _pending.add(done);
    try {
      return await task;
    } finally {
      _pending.remove(done);
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    await Future.wait(_pending.toList());
    await file.close();
  }
}
