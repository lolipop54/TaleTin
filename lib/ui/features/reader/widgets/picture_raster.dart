import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../../../platform/channels/picture_regions.dart';
import '../../../../platform/channels/windows_file_path.dart';

/// 只解码第一帧。用物理像素向上取整成少数档位，缩放拖动和窗口微调可以复用图片。
class PictureRaster extends ImageProvider<PictureRaster> {
  const PictureRaster._(this.path, this.width, this.height, this.cover);
  factory PictureRaster(String path, Size pixels, {bool cover = false}) {
    int dimension(double n) => ((n.ceil() + 63) ~/ 64 * 64).clamp(64, 8192);
    return PictureRaster._(
      // 便携版的书库可能很深。首帧解码和原生条漫切片必须能打开同一个文件。
      Platform.isWindows && path.length >= 260 ? windowsLongPath(path) : path,
      dimension(pixels.width),
      dimension(pixels.height),
      cover,
    );
  }
  final String path;
  final int width, height;
  final bool cover;
  @override
  Future<PictureRaster> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(
    PictureRaster key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load());

  /// 由全屏查看器持有和释放单帧，长图同样遵守分辨率和像素数限制。
  Future<ImageInfo> galleryFrame() => _load();

  Future<Uint8List> thumbnail() async {
    final info = await _load();
    try {
      return (await info.image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
    } finally {
      info.dispose();
    }
  }

  /// 普通页走 Flutter 首帧。超长图按原始行定位，解码器不支持切片时裁切限尺寸的预览。
  Future<ui.Image> band(
    int top,
    int bottom,
    int sourceHeight,
    int outputWidth,
    int outputHeight,
  ) async {
    if (top == 0 && bottom == sourceHeight) return (await _load()).image;
    final region = await _region(top, bottom, outputWidth, outputHeight);
    if (region != null) return region;
    final preview = await _load();
    try {
      final image = preview.image;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        image,
        Rect.fromLTRB(
          0,
          image.height * top / sourceHeight,
          image.width.toDouble(),
          image.height * bottom / sourceHeight,
        ),
        Rect.fromLTWH(0, 0, outputWidth.toDouble(), outputHeight.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(outputWidth, outputHeight);
      } finally {
        picture.dispose();
      }
    } finally {
      preview.dispose();
    }
  }

  Future<ui.Image?> _region(int top, int bottom, int w, int h) async {
    final pixels = await pictureRegion(path, top, bottom, w, h);
    if (pixels == null) return null;
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  Future<ImageInfo> _load() async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final w = descriptor.width, h = descriptor.height;
        final factor = cover
            ? math.max(width / w, height / h)
            : math.min(width / w, height / h);
        // 单页最多约 32 MiB，不随拖动放大到整本漫画的原始像素大小。
        final scale = math.min(
          factor,
          math.min(
            1.0,
            math.min(
              8192 / math.max(w, h),
              math.sqrt(8 * 1024 * 1024 / (w * h)),
            ),
          ),
        );
        final tw = math.max(1, (w * scale).round()),
            th = math.max(1, (h * scale).round());
        if (w * h > 16000000 || h > 8192) {
          final preview = await _region(0, h, tw, th);
          if (preview != null) return ImageInfo(image: preview);
        }
        final codec = await descriptor.instantiateCodec(
          targetWidth: tw,
          targetHeight: th,
        );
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
  bool operator ==(Object other) =>
      other is PictureRaster &&
      path == other.path &&
      width == other.width &&
      height == other.height &&
      cover == other.cover;
  @override
  int get hashCode => Object.hash(path, width, height, cover);
}
