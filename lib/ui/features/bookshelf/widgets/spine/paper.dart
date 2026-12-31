part of 'spine_shelf.dart';

// 平滑印刷封皮的反光主要出现在折边和迎光的角度，保留原图的印刷细节。
class PaperStock {
  // 渐变本身与翻书角度无关。把色带只画一次，每帧按原来的起点和方向铺开。
  final _edges = makeBinding();
  final _shine = _makeSheen();
  final _pages = _strip(
    const [
      Color(0xffc5b8a3),
      Color(0xfff7f2e6),
      Color(0xffede6d8),
      Color(0xffc3b59f),
    ],
    const [0, .20, .78, 1],
  );

  static ui.Image _strip(List<Color> colors, List<double> stops) {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 256, 1),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(256, 0),
          colors,
          stops,
        ),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(256, 1);
    picture.dispose();
    return image;
  }

  static ui.ImageShader _gradient(
    ui.Image strip,
    double x,
    double y,
    double dx,
    double dy,
  ) {
    // 第一列将色带的横轴对准渐变方向，第二列取垂线，垂直方向重复同一行颜色。
    final transform = Matrix4.identity()
      ..setEntry(0, 0, dx / strip.width)
      ..setEntry(1, 0, dy / strip.width)
      ..setEntry(0, 1, -dy)
      ..setEntry(1, 1, dx)
      ..setTranslationRaw(x, y, 0);
    return ui.ImageShader(
      strip,
      TileMode.clamp,
      TileMode.clamp,
      transform.storage,
      filterQuality: FilterQuality.low,
    );
  }

  void dispose() {
    _edges.dispose();
    _shine.dispose();
    _pages.dispose();
  }

  // 把横向和纵向的渐变进度分别当作图片的 x 和 y。沿对角线相加，
  // 每 256 像素走完整条色带。左边留出一段透明区域，供正面高光移出时使用。
  static ui.Image _makeSheen() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 768, 256),
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(256, 0),
          const Offset(384, 128),
          const [Color(0x00fffdf7), Color(0xfffffdf7), Color(0x00fffdf7)],
          const [0, .48, 1],
        ),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(768, 256);
    picture.dispose();
    return image;
  }

  void sheen(Canvas c, Rect r, double turn) {
    final src = sheenSource(r.size, turn);
    if (src == null) return;
    final glow = exp(-pow((turn - .74) / .25, 2));
    c.drawImageRect(
      _shine,
      src,
      r,
      Paint()
        ..filterQuality = FilterQuality.low
        ..color = Colors.white.withValues(alpha: .015 + .066 * glow),
    );
  }

  // 将原来斜向渐变的投影距离换算为贴图取样范围，保持不同宽高比的反光角度。
  // 左上角已经越过渐变终点时，整面都是透明的。
  static Rect? sheenSource(Size size, double turn) {
    final dx = size.width * 1.32, dy = size.height * .29;
    final unit = 256 / (dx * dx + dy * dy);
    final width = size.width * dx * unit;
    final center = .28 + (turn - .74) * 1.6;
    final start = (.66 - center) * width;
    if (start >= 256) return null;
    return Rect.fromLTWH(256 + start, 0, width, size.height * dy * unit);
  }

  Path pages(Canvas c, Form3D b, Color ink) {
    final t = b.t, h = b.h, w = b.w;
    final inset = min(t * .10, h * .005);
    final left = -t / 2 + inset, right = t / 2 - inset;
    Offset p(double x, double d) => b.at(x, d, h);
    Path strip(double x, double end) =>
        Path()..addPolygon([p(x, 0), p(end, 0), p(end, w), p(x, w)], true);
    final board = strip(-t / 2, t / 2);
    c.drawPath(board, Paint()..color = ink);
    final paper = strip(left, right);
    final bounds = paper.getBounds();
    if (bounds.height < .35) return board;
    final shader = _gradient(_pages, bounds.left, bounds.top, 0, bounds.height);
    c.drawPath(paper, Paint()..shader = shader);
    shader.dispose();
    final pen = Paint()..strokeWidth = (h * .0012).clamp(.25, .55);
    // 纸帖疏密略有变化，所有线条沿纸张深度投影。
    final count = (t / h * 230).round().clamp(6, 36);
    final light = <Offset>[], dark = <Offset>[];
    final seed = b.book.id.hashCode % 101;
    for (int j = 1; j < count; j++) {
      final x = left + (right - left) * (j + .22 * sin(j * 31 + seed)) / count;
      (j % 3 == 0 ? dark : light)
        ..add(p(x, 0))
        ..add(p(x, w));
    }
    // 每两点仍是一条独立的纸边，整本书的同色线一次画完。
    c.drawPoints(
      ui.PointMode.lines,
      light,
      pen..color = const Color(0x32fffefa),
    );
    c.drawPoints(
      ui.PointMode.lines,
      dark,
      pen..color = const Color(0x25594e42),
    );
    pen
      ..strokeWidth = inset * .9
      ..color = const Color(0x67504233);
    c.drawLine(p(left, 0), p(left, w), pen);
    c.drawLine(p(right, 0), p(right, w), pen);
    return board;
  }

  void binding(Canvas c, Rect r, Form3D b) {
    final edges = _edges;
    sheen(c, r, b.sine.abs());
    c.save();
    // 翻到封底时，折槽要在右侧，和书脊相接。
    if (!b.facing) {
      c.translate(r.width, 0);
      c.scale(-1, 1);
    }
    c.drawImageRect(
      edges,
      Rect.fromLTWH(0, 0, edges.width.toDouble(), edges.height.toDouble()),
      r,
      Paint()..filterQuality = FilterQuality.low,
    );
    c.restore();
  }

  // 折槽和包边的位置只取决于封面的比例。整排书共用一张透明贴图，
  // 角度改变时只重算上面的反光，封底照旧左右翻转。
  static ui.Image makeBinding() {
    const r = Rect.fromLTWH(0, 0, 768, 1024);
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder);
    c.drawRect(
      r,
      Paint()
        ..shader = const LinearGradient(
          colors: [
            Color(0x53140f0b),
            Color(0x32fffdf8),
            Color(0x09261a0c),
            Color(0x33251f1b),
            Color(0x27fffdf8),
            Colors.transparent,
            Colors.transparent,
            Color(0x20201910),
            Color(0x2cfffdf5),
            Color(0x5722160e),
          ],
          stops: [0, .009, .024, .036, .044, .075, .968, .987, .994, 1],
        ).createShader(r),
    );
    // 纸包边：上沿受光，下沿只有窄窄的一道暗线。
    c.drawRect(
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x4ffffbf5),
            Colors.transparent,
            Colors.transparent,
            Color(0x160e0803),
            Color(0x6523190d),
          ],
          stops: [0, .006, .97, .995, 1],
        ).createShader(r),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(r.width.toInt(), r.height.toInt());
    picture.dispose();
    return image;
  }
}
