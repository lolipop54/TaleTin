import 'dart:ffi';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:pdfium_flutter/pdfium_flutter.dart' as native;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../../domain/models/book_document.dart';
import 'pdf_page_preparation.dart';

/// 范围读取时一次只占用原生队列一页。逐字矩形留在工作线程，返回排好的段落。
ChapterContent readPdfPageContent((int, int) request) {
  final (address, index) = request;
  final page = readPdfImportBatch((address, index, index + 1, '')).single;
  return buildPdfPageContent(page).$1;
}

/// 在 pdfrx 自己的 PDFium 工作线程上执行。用同一个打开的页读取尺寸、文字和插图。
/// 每批限制页数与时间，让原页显示和取消导入都有机会在批次之间执行。
List<PdfPagePreparation> readPdfImportBatch((int, int, int, String) request) {
  final (address, first, pageCount, directory) = request;
  final api = native.pdfiumBindings;
  final document = native.FPDF_DOCUMENT.fromAddress(address);
  final result = <PdfPagePreparation>[];
  final clock = Stopwatch()..start();
  for (var index = first; index < pageCount; index++) {
    final page = api.FPDF_LoadPage(document, index);
    if (page == nullptr) throw FormatException('无法读取 PDF 第 ${index + 1} 页');
    try {
      final width = api.FPDF_GetPageWidthF(page);
      final height = api.FPDF_GetPageHeightF(page);
      final rotation = api.FPDFPage_GetRotation(page);
      final raw = _pageText(page);
      // 空文字层一定按整页图保存。此时不必逐条计算漫画图块或矢量对象的边界。
      final figures = raw == null || raw.fullText.trim().isEmpty
          ? const <List<double>>[]
          : _illustrations(page, width.round(), height.round());
      result.add((raw, width, height, rotation, figures, directory, index));
    } finally {
      api.FPDF_ClosePage(page);
    }
    if (result.length == 16 || clock.elapsedMilliseconds >= 12) break;
  }
  return result;
}

/// 与 pdfrx 的 loadText 保持相同的字符与裁剪框坐标。带隐藏文字的扫描页也读取文字层。
PdfPageRawText? _pageText(native.FPDF_PAGE page) {
  final api = native.pdfiumBindings;
  final text = api.FPDFText_LoadPage(page);
  if (text == nullptr) return null;
  try {
    final count = api.FPDFText_CountChars(text);
    if (count <= 0) return null;
    return using((arena) {
      final crop = arena<native.FS_RECTF>();
      api.FPDF_GetPageBoundingBox(page, crop);
      final x = crop.ref.left, y = crop.ref.bottom;
      final box = arena<Double>(4);
      final chars = StringBuffer();
      final rects = <PdfRect>[];
      for (var i = 0; i < count; i++) {
        chars.writeCharCode(api.FPDFText_GetUnicode(text, i));
        api.FPDFText_GetCharBox(text, i, box, box + 2, box + 3, box + 1);
        rects.add(PdfRect(box[0] - x, box[1] - y, box[2] - x, box[3] - y));
      }
      return PdfPageRawText(chars.toString(), rects);
    });
  } finally {
    api.FPDFText_ClosePage(text);
  }
}

/// 把图像和矢量边界换算成包含旋转与裁剪的实际页面坐标，沿用原有图文混排规则。
List<List<double>> _illustrations(
  native.FPDF_PAGE page,
  int width,
  int height,
) {
  final api = native.pdfiumBindings;
  return using((arena) {
    final left = arena<Float>(), bottom = arena<Float>();
    final right = arena<Float>(), top = arena<Float>();
    final dx = arena<Int>(), dy = arena<Int>();
    final result = <List<double>>[];
    void collect(
      native.FPDF_PAGEOBJECT object,
      List<double> matrix,
      int depth,
    ) {
      final type = api.FPDFPageObj_GetType(object);
      if (type == 5 && depth < 32) {
        final m = arena<native.FS_MATRIX>();
        if (api.FPDFPageObj_GetMatrix(object, m) == 0) return;
        final n = m.ref;
        final combined = [
          matrix[0] * n.a + matrix[2] * n.b,
          matrix[1] * n.a + matrix[3] * n.b,
          matrix[0] * n.c + matrix[2] * n.d,
          matrix[1] * n.c + matrix[3] * n.d,
          matrix[0] * n.e + matrix[2] * n.f + matrix[4],
          matrix[1] * n.e + matrix[3] * n.f + matrix[5],
        ];
        for (var i = 0; i < api.FPDFFormObj_CountObjects(object); i++) {
          collect(api.FPDFFormObj_GetObject(object, i), combined, depth + 1);
        }
        return;
      }
      if (type != 3 && type != 2 && type != 4) return;
      if (api.FPDFPageObj_GetBounds(object, left, bottom, right, top) == 0) {
        return;
      }
      final xs = <double>[], ys = <double>[];
      for (final x in [left.value, right.value]) {
        for (final y in [bottom.value, top.value]) {
          api.FPDF_PageToDevice(
            page,
            0,
            0,
            width,
            height,
            0,
            matrix[0] * x + matrix[2] * y + matrix[4],
            matrix[1] * x + matrix[3] * y + matrix[5],
            dx,
            dy,
          );
          xs.add(dx.value / width);
          ys.add(dy.value / height);
        }
      }
      final x = xs.reduce(math.min).clamp(0.0, 1.0);
      final y = ys.reduce(math.min).clamp(0.0, 1.0);
      final w = xs.reduce(math.max).clamp(0.0, 1.0) - x;
      final h = ys.reduce(math.max).clamp(0.0, 1.0) - y;
      if (w > .025 && h > .015 && w * h > .0015) {
        result.add([x, y, w, h]);
      }
    }

    for (var i = 0; i < api.FPDFPage_CountObjects(page); i++) {
      collect(api.FPDFPage_GetObject(page, i), [1, 0, 0, 1, 0, 0], 0);
    }
    return result;
  });
}
