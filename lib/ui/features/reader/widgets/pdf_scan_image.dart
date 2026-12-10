import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../../../domain/repositories/chapter_content_repository.dart';

/// 缓存键包含源摘要目录和实际渲染宽度。正文复用 Flutter 的有界图片缓存。
class PdfScanImage extends ImageProvider<PdfScanImage> {
  const PdfScanImage(this.path, this.width, this.render);
  final String path;
  final int width;
  final PdfScanLoader render;

  @override
  Future<PdfScanImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    PdfScanImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    // 大图查看或旧版本生成的完整 PNG 也能供正文使用。
    for (final file in [File('$path.screen-$width.png'), File(path)]) {
      if (!await file.exists()) continue;
      try {
        final codec = await ui.instantiateImageCodec(
          await file.readAsBytes(),
          targetWidth: width,
          allowUpscaling: false,
        );
        try {
          return ImageInfo(image: (await codec.getNextFrame()).image);
        } finally {
          codec.dispose();
        }
      } on Exception {
        // 缓存损坏或已被其它窗口回收时，从 PDF 重建。
      }
    }
    final (w, h, pixels) = await render(width);
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    try {
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: w,
        height: h,
        pixelFormat: ui.PixelFormat.bgra8888,
      );
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          return ImageInfo(image: (await codec.getNextFrame()).image);
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  @override
  int get hashCode => Object.hash(path, width);
  @override
  bool operator ==(Object other) =>
      other is PdfScanImage && other.path == path && other.width == width;
}
