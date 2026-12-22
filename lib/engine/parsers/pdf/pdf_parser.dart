import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../../core/concurrency/background_compute.dart';
import '../../../core/diagnostics/import_timing.dart';
import '../../../core/errors/import_error.dart';
import '../../../core/io/source_digest.dart';
import '../../../core/io/source_fingerprint.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/source_content_index.dart';
import '../../../domain/services/book_parser.dart';
import 'pdf_file.dart';
import 'pdf_import_pages.dart';
import 'pdf_page_preparation.dart';

/// PDF不做OCR：文字层转标准正文，无可用正文的页面生成一个整页图片块。
/// 每个物理页有稳定的内部章节ID；对用户显示的目录始终来自原文件大纲。
class PdfParser {
  const PdfParser();
  Future<BookDocument> parse(
    ParseRequest request, {
    required ParseProgress onProgress,
    ParseCover? onCover,
  }) async {
    final timing = traceImportPerf ? ImportTiming('pdf-import') : null;
    final PdfFile pdf;
    try {
      pdf = await PdfFile.open(request.sourcePath, progressive: true);
    } catch (error) {
      throw ImportFailure(
        ImportErrorCode.invalidContainer,
        'PDF无法打开，文件可能已损坏或需要密码：$error',
      );
    }
    try {
      timing?.mark('open');
      final pages = pdf.document.pages;
      if (pages.isEmpty) throw const FormatException('PDF没有可阅读页面');
      if (pages.length > 20000) throw const FormatException('PDF页数超过20000页');
      await Directory(request.workDir).create(recursive: true);
      final cover = await pdf.render(0, 360);
      final coverFile = File(p.join(request.workDir, 'res', 'cover.png'));
      await coverFile.parent.create(recursive: true);
      await coverFile.writeAsBytes(cover);
      onCover?.call(cover);
      timing?.mark('cover');
      final chapters = <Chapter>[];
      final locations = <String, List<Object>>{};
      final images = <String, List<int>>{};
      final heights = <double>[];
      // 该文档由本次解析独占，所有原生访问排在 pdfrx 自己的队列内，最后再关闭。
      final handle = await pdf.document.useNativeDocumentHandle(
        (address) => address,
      );
      Future<List<PdfPagePreparation>> read(int first) =>
          PdfrxEntryFunctions.instance.compute(readPdfImportBatch, (
            handle,
            first,
            pages.length,
            request.workDir,
          ));
      Future<void> indexPages() async {
        var batch = await read(0);
        while (batch.isNotEmpty) {
          final next = chapters.length + batch.length;
          final ready = backgroundCompute(preparePdfImportBatch, batch);
          // 最多预读一批。读取或写入失败时，先等两项都结束再释放文档和暂存区。
          final (indexed, following) = await (
            ready,
            next < pages.length
                ? read(next)
                : Future.value(<PdfPagePreparation>[]),
          ).wait;
          for (var i = 0; i < indexed.length; i++) {
            final (chapter, pictures) = indexed[i];
            chapters.add(chapter);
            heights.add(batch[i].$3);
            images.addAll(pictures);
            locations[chapter.id] = [chapter.ordinal];
            onProgress(chapters.length / pages.length);
          }
          batch = following;
        }
      }

      // 文件校验使用独立的只读句柄。PDFium 仍按队列逐批读取，失败也要等两边
      // 都结束，才能关闭文档、清理暂存区。不能占用准备页面数据的公共计算队列。
      late final String digest;
      await Future.wait<void>([
        parallelImportDigest(request.sourcePath).then((value) {
          digest = value;
        }),
        indexPages(),
      ]);
      timing?.mark('pages_index_and_digest');
      final outline = await pdf.document.loadOutline();
      final (toc, tocPositions) = await backgroundCompute(preparePdfOutline, (
        outline,
        chapters,
        heights,
        request.workDir,
        request.contentVersion,
      ));
      final stat = File(request.sourcePath).statSync();
      timing?.mark('outline');
      timing?.report(counts: {'pages': pages.length});
      return BookDocument(
        title: p.basenameWithoutExtension(request.displayName),
        author: '',
        chapters: chapters,
        toc: toc,
        tocRevision: kTocRevision,
        coverPath: 'res/cover.png',
        coverWidth: 360,
        coverHeight: (360 * pages.first.height / pages.first.width).round(),
        sourceIndex: SourceContentIndex(
          format: 'pdf',
          sourceDigest: digest,
          sourceBytes: stat.size,
          sourceStamp: sourceFingerprint(stat),
          chapters: locations,
          images: images,
          tocPositions: tocPositions,
        ),
      );
    } finally {
      await pdf.close();
    }
  }
}
