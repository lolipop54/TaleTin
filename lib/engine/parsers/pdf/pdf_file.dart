import 'dart:isolate';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../../core/diagnostics/reader_work_trace.dart';

/// PDFium负责字体、裁剪、透明图片及矢量绘制；所有调用经过引擎的原生任务串行器。
/// 本类不访问平台通道，因此导入和按需资源准备均可在后台isolate使用。
class PdfFile {
  PdfFile._(this.document);
  final PdfDocument document;
  // 原页控制器和电子书仓库各持一份引用，最后一个离开后释放原生文档。
  int _owners = 1;
  Future<void> _measuring = Future.value();
  static Future<PdfFile> openForReading(String path) =>
      open(path, progressive: true);

  PdfFile retain() {
    _owners++;
    return this;
  }

  /// 渐进打开后其余页的尺寸是占位值。加载真正的裁剪框和旋转后再绘制。
  Future<PdfPage> pageAt(int index) async {
    if (!document.pages[index].isLoaded) {
      final task = _measuring.then((_) async {
        if (!document.pages[index].isLoaded) {
          await document.reloadPages(pageNumbersToReload: [index + 1]);
        }
      });
      _measuring = task.then<void>((_) {}, onError: (Object _) {});
      await task;
    }
    return document.pages[index];
  }

  static Future<void>? _initializing;

  /// PDFium 在后台按文件偏移索取数据，沿用本地的逐页测量和绘制队列。
  static Future<PdfFile> openRemote(
    String identity,
    int length,
    Future<int> Function(Uint8List, int, int) read,
  ) async {
    await (_initializing ??= pdfrxInitialize(
      tmpPath: Directory.systemTemp.path,
    ));
    return PdfFile._(
      await PdfDocument.openCustom(
        sourceName: identity,
        fileSize: length,
        read: read,
        maxSizeToCacheOnMemory: 0,
        useProgressiveLoading: true,
      ),
    );
  }

  static Future<PdfFile> open(String path, {bool progressive = false}) async {
    // Android后台isolate没有HOME环境变量；显式使用系统临时目录，且不复制源书。
    await traceReaderWork(
      'pdf.initialize',
      () =>
          _initializing ??= pdfrxInitialize(tmpPath: Directory.systemTemp.path),
    );
    return PdfFile._(
      await traceReaderWork(
        'pdf.open_document',
        () => PdfDocument.openFile(path, useProgressiveLoading: progressive),
      ),
    );
  }

  Future<Uint8List> render(
    int index,
    int width, {
    List<double> box = const [0, 0, 1, 1],
  }) async {
    final data = await raster(index, width, box: box);
    // 需要落盘的电子书图片在后台编码；原页显示直接使用像素，省掉PNG往返。
    return encode(data);
  }

  static Future<Uint8List> encode((int, int, Uint8List) data) =>
      Isolate.run(() => _encode(data));

  Future<(int, int, Uint8List)> raster(
    int index,
    int width, {
    List<double> box = const [0, 0, 1, 1],
  }) async {
    final page = await pageAt(index);
    width = math.min(
      width,
      math.max(
        1,
        math
            .sqrt(4000000 * page.width * box[2] / (page.height * box[3]))
            .floor(),
      ),
    );
    final scale = width / (page.width * box[2]);
    final fullWidth = page.width * scale, fullHeight = page.height * scale;
    final image = await traceReaderWork(
      'pdf.raster',
      () => page.render(
        x: (box[0] * fullWidth).round(),
        y: (box[1] * fullHeight).round(),
        width: width,
        height: math.max(1, (box[3] * fullHeight).round()),
        fullWidth: fullWidth,
        fullHeight: fullHeight,
        backgroundColor: 0xffffffff,
      ),
      {'page': index, 'width': width},
    );
    if (image == null) throw const FormatException('PDF页面无法绘制');
    final data = (image.width, image.height, Uint8List.fromList(image.pixels));
    image.dispose();
    return data;
  }

  static Uint8List _encode((int, int, Uint8List) data) => Uint8List.fromList(
    img.encodePng(
      img.Image.fromBytes(
        width: data.$1,
        height: data.$2,
        bytes: data.$3.buffer,
        order: img.ChannelOrder.bgra,
      ),
      level: 1,
    ),
  );

  Future<void> close() async {
    if (--_owners > 0) return;
    await _measuring;
    await document.dispose();
  }
}
