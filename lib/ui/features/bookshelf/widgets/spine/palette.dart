part of 'spine_shelf.dart';

class _Patch {
  double r = 0, g = 0, b = 0, weight = 0;
  void add(double x, double y, double z, double w) {
    weight += w;
    r += (x - r) * w / weight;
    g += (y - g) * w / weight;
    b += (z - b) * w / weight;
  }

  double get score {
    final high = max(r, max(g, b)), low = min(r, min(g, b));
    // 纯白留白较多时，保留成片的彩色插图。米色纸张仍可作为主色。
    final white = ((low - 226) / 26).clamp(0.0, 1.0);
    return weight * (1 + min(1.1, (high - low) / 85)) * (1 - .78 * white);
  }
}

Future<Color> coverInk(ui.Image image) async {
  const w = 32, h = 44;
  final record = ui.PictureRecorder();
  Canvas(record).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    const Rect.fromLTWH(0, 0, 32, 44),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final pic = record.endRecording();
  final small = await pic.toImage(w, h);
  pic.dispose();
  final data = await small.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  small.dispose();
  const fallback = Color(0xff766f65);
  if (data == null) return fallback;
  final patches = <_Patch>[];
  for (int y = 2; y < h - 2; y++) {
    for (int x = 1; x < w - 1; x++) {
      final i = 4 * (y * w + x);
      if (data.getUint8(i + 3) < 180) continue;
      final r = data.getUint8(i).toDouble(),
          g = data.getUint8(i + 1).toDouble(),
          b = data.getUint8(i + 2).toDouble();
      // 跳过裁切边。相近的颜色归到一起，左侧装订处权重更高。
      _Patch? nearest;
      double best = 54 * 54;
      for (final p in patches) {
        final dr = p.r - r, dg = p.g - g, db = p.b - b;
        final d = dr * dr + dg * dg + db * db;
        if (d < best) {
          nearest = p;
          best = d;
        }
      }
      if (nearest == null) {
        nearest = _Patch();
        patches.add(nearest);
      }
      nearest.add(r, g, b, x < 7 ? 3 : 1);
    }
  }
  if (patches.isEmpty) return fallback;
  final p = patches.reduce((a, b) => a.score >= b.score ? a : b);
  // 纸白和纯黑都留少量明暗空间，以便看清装订折痕。
  int channel(double v) => (v * .89 + 12).round();
  return Color.fromARGB(255, channel(p.r), channel(p.g), channel(p.b));
}
