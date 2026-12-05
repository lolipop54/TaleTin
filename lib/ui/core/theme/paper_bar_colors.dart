import 'dart:typed_data';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

typedef PaperBarColors = ({Color top, Color bottom});
typedef PaperDraw = void Function(Canvas canvas);

/// 缓存属于本次阅读。只保存颜色和进行中的取色，邻页并发预读共用同一次读回。
class PaperBarCache extends ValueNotifier<PaperBarColors?> {
  PaperBarCache() : super(null);
  final _samples = <Object, Future<PaperBarColors>>{};
  final _finished = <Object, PaperBarColors>{};
  bool _covered = false;
  PaperBarColors? _pending;

  void show(PaperBarColors colors) {
    if (_covered) {
      _pending = colors;
    } else {
      value = colors;
    }
  }

  /// 目录跳转、换主题或旋转时，正文可能还盖着旧页截图。栏色一起等交接。
  void hold(bool covered) {
    _covered = covered;
    if (!covered && _pending != null) {
      value = _pending;
      _pending = null;
    }
  }

  PaperBarColors? ready(Object key) => _finished[key];

  Future<PaperBarColors> prepare(Object key, Rect paper, PaperDraw draw) {
    final existing = _samples.remove(key);
    if (existing != null) {
      _samples[key] = existing;
      return existing;
    }
    late final Future<PaperBarColors> job;
    job = samplePaperBars(paper, draw).then(
      (colors) {
        if (identical(_samples[key], job)) _finished[key] = colors;
        return colors;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_samples[key], job)) _samples.remove(key);
        Error.throwWithStackTrace(error, stack);
      },
    );
    _samples[key] = job;
    if (_samples.length > 12) {
      final oldest = _samples.keys.first;
      _samples.remove(oldest);
      _finished.remove(oldest);
    }
    return job;
  }

  @override
  void dispose() {
    _samples.clear();
    _finished.clear();
    super.dispose();
  }
}

/// 在真实纸面坐标里只取上下各 8dp。两条带合在一次 48×4 读回中，
/// 不生成整页位图，不画页码、正文或书边阴影。
Future<PaperBarColors> samplePaperBars(Rect paper, PaperDraw draw) async {
  const width = 48, rows = 2;
  final depth = math.min(8.0, paper.height / 2);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var i = 0; i < 2; i++) {
    canvas.save();
    canvas.translate(0, (rows * i).toDouble());
    canvas.clipRect(const Rect.fromLTWH(0, 0, 48, 2));
    canvas.scale(width / paper.width, rows / depth);
    canvas.translate(-paper.left, -(i == 0 ? paper.top : paper.bottom - depth));
    draw(canvas);
    canvas.restore();
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, rows * 2);
    try {
      final bytes = (await image.toByteData())!;
      Color band(int first) => _dominantPaperColor([
        for (var x = 0; x < width; x++)
          [
            for (var c = 0; c < 3; c++)
              (bytes.getUint8((first * width + x) * 4 + c) +
                      bytes.getUint8(((first + 1) * width + x) * 4 + c)) ~/
                  2,
          ],
      ]);
      return (top: band(0), bottom: band(rows));
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Color _dominantPaperColor(List<List<int>> pixels) {
  // 相近色合并计数，少量裂纹、高光不应把整栏带偏。
  var best = 0;
  var color = const Color(0xff000000);
  for (final seed in pixels) {
    var count = 0, r = 0, g = 0, b = 0;
    for (final p in pixels) {
      final dr = p[0] - seed[0], dg = p[1] - seed[1], db = p[2] - seed[2];
      if (dr * dr + dg * dg + db * db > 28 * 28) continue;
      count++;
      r += p[0];
      g += p[1];
      b += p[2];
    }
    if (count > best) {
      best = count;
      color = Color.fromARGB(255, r ~/ count, g ~/ count, b ~/ count);
    }
  }
  return color;
}

/// 阅读背景解码时保留上下各 1/8 的小样。应用主题后才混合透明像素，
/// 同一张图无需随页翻动读回 GPU。按实际纸高取最靠边的约 8dp。
class TexturePaperBands {
  TexturePaperBands._(this.bytes);
  final ByteData bytes;
  final _colors = <(Color, int), PaperBarColors>{};
  static const width = 48, rows = 24;

  static Future<TexturePaperBands> load(ui.Image image) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final h = image.height / 8;
    for (var side = 0; side < 2; side++) {
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(
          0,
          side == 0 ? 0 : image.height - h,
          image.width.toDouble(),
          h,
        ),
        Rect.fromLTWH(
          0,
          (side * rows).toDouble(),
          width.toDouble(),
          rows.toDouble(),
        ),
        Paint()..filterQuality = FilterQuality.low,
      );
    }
    final picture = recorder.endRecording();
    try {
      final small = await picture.toImage(width, rows * 2);
      try {
        return TexturePaperBands._(
          (await small.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!,
        );
      } finally {
        small.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  PaperBarColors colors(Color base, double height) {
    final count = (8 / height * 8 * rows).round().clamp(1, rows);
    return _colors.putIfAbsent((base, count), () {
      final rgb = base.toARGB32();
      Color band(int start) => _dominantPaperColor([
        for (var x = 0; x < width; x++)
          [
            for (var c = 0; c < 3; c++)
              _channel(x, c, start, count, (rgb >> (16 - c * 8)) & 255),
          ],
      ]);
      return (top: band(0), bottom: band(2 * rows - count));
    });
  }

  int _channel(int x, int channel, int start, int count, int base) {
    var sum = 0;
    for (var y = start; y < start + count; y++) {
      final i = (y * width + x) * 4;
      final alpha = bytes.getUint8(i + 3);
      sum += bytes.getUint8(i + channel) * alpha + base * (255 - alpha);
    }
    return (sum / (count * 255)).round();
  }
}
