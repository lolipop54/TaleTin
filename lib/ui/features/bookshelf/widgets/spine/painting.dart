part of 'spine_shelf.dart';

class _Art extends CustomPainter {
  _Art(this.stage, this.cache, this.shape);
  final _CoverCache cache;
  final Form3D? shape;
  final Stage stage;
  void label(
    Canvas c,
    String s,
    Offset p,
    double size,
    Color color, {
    double maxW = 1000,
  }) {
    final text = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: size, color: color, height: 1.05),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxW);
    text.paint(c, p - Offset(text.width / 2, text.height / 2));
    text.dispose();
  }

  void shadow(Canvas c, Form3D b) {
    // 将同一张柔影沿书的底边铺开，侧面的投影向后收。滑动中不再逐本执行高斯模糊。
    final points = b.foot;
    final near = points[0].dy > points[1].dy ? points[0] : points[1];
    final edge = b.facing ? points[2] : points[3];
    final far = (edge.dx - near.dx).abs() > b.t
        ? edge
        : (near == points[0] ? points[1] : points[0]);
    final lo = near.dx < far.dx ? near : far,
        hi = near.dx < far.dx ? far : near;
    final width = max(1.0, hi.dx - lo.dx);
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: b.opacity)
      ..filterQuality = FilterQuality.low;
    final base = Rect.fromPoints(
      points[0],
      points[2],
    ).expandToInclude(Rect.fromPoints(points[1], points[3]));
    c.drawImageRect(
      cache.shadow,
      const Rect.fromLTWH(0, 0, 128, 64),
      Rect.fromCenter(
        center: base.center + Offset(b.h * .068, -b.h * .016),
        width: base.width + b.h * .32,
        height: b.h * .145,
      ),
      paint,
    );
    c.save();
    c.translate(lo.dx, lo.dy);
    c.skew(0, (hi.dy - lo.dy) / width);
    c.drawImageRect(
      cache.shadow,
      const Rect.fromLTWH(0, 64, 128, 64),
      Rect.fromLTWH(-width * .1, -4.5, width * 1.2, 9),
      paint,
    );
    c.restore();
  }

  void drawBook(Canvas c, Form3D b) {
    final book = b.book;
    final t = b.t, w = b.w, h = b.h;

    final ink = cache.ink(book);
    final pale = ink.computeLuminance() > .185
        ? const Color(0xff161515)
        : const Color(0xfffffcf6);
    final top = cache.paper.pages(c, b, ink);
    c.drawPath(b.spine, Paint()..color = ink);
    final rect = b.spine.getBounds();
    // 印刷排版只使用实体宽高。整块文字与书脊使用完全相同的投影。
    if (rect.width > .35) {
      final denom = b.lens - b.depth;
      final rotation = b.sine;
      final m = Matrix4.zero()
        ..setEntry(0, 0, b.cosine * b.lens / denom)
        ..setEntry(0, 3, b.x * b.lens / denom)
        ..setEntry(1, 0, -b.eye * rotation / denom)
        ..setEntry(1, 1, b.lens / denom)
        ..setEntry(1, 3, (b.eye - h) * b.lens / denom - b.eye)
        ..setEntry(2, 2, 1)
        ..setEntry(3, 0, rotation / denom)
        ..setEntry(3, 3, 1);
      c.save();
      c.transform(m.storage);
      final rect = Rect.fromLTWH(-t / 2, 0, t, h);
      final no = b.index % stage.count + 1;
      cache.printOn(c, (book.title, no, pale, t, h), rect, (c) {
        // 上下包边和两侧明暗与文字一起印好，随书脊投影，无需每帧单独裁剪。
        c.drawRect(
          rect,
          Paint()
            ..shader = const LinearGradient(
              colors: [
                Color(0x590f0905),
                Color(0x2dfffefc),
                Color(0x0dfffefc),
                Colors.transparent,
                Color(0x080c0a09),
                Color(0x28100c08),
                Color(0x540f0905),
              ],
              stops: [0, .043, .10, .28, .81, .963, 1],
            ).createShader(rect),
        );

        c.drawRect(
          rect,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x85fff9ea),
                Colors.transparent,
                Colors.transparent,
                Color(0x56251b0e),
              ],
              stops: [0, .008, .99, 1],
            ).createShader(rect),
        );
        final font = min(t * .61, h * .054);
        SpineTitle.layout(
          book.title,
          TextStyle(fontSize: font, height: 1.05),
          h * .62,
        ).paint(c, rect.center, pale);
        label(
          c,
          '$no'.padLeft(2, '0'),
          Offset(rect.center.dx, rect.top + rect.height * .09),
          font * .69,
          pale,
        );
        label(
          c,
          '✦',
          Offset(rect.center.dx, rect.bottom - rect.height * .08),
          font * .75,
          pale,
        );
      }, spine: true);
      c.restore();
    }
    // 书架使用纯色底。直接在已画好的各个面上叠加底色，
    // 避免为每本书离屏合成及裁剪下方阴影，书页底部也始终不透光。
    if (b.opacity < .999) {
      final fade = Paint()
        ..color = cache.background.withValues(alpha: 1 - b.opacity);
      c.drawPath(b.spine, fade);
      c.drawPath(top, fade);
    }
    if (b.facing) return;
    final cs = b.cosine;
    c.save();
    c.transform(b.projection().storage);
    final cover = Rect.fromLTWH(0, 0, w, h);
    cache.printOn(c, (book.title, ink, w, h), cover, (c) {
      c.drawRect(cover, Paint()..color = ink);
      label(
        c,
        book.title,
        Offset(w / 2, h * .27),
        w * .088,
        pale,
        maxW: w * .87,
      );
      for (int i = 0; i < 9; i++) {
        c.drawRect(
          Rect.fromLTWH(
            w * .16,
            h * (.39 + i * .019),
            w * (i == 8 ? .38 : .68),
            h * .003,
          ),
          Paint()..color = pale.withAlpha(120),
        );
      }
      c.drawRect(
        Rect.fromLTWH(.52 * w, .84 * h, .35 * w, .08 * h),
        Paint()..color = Colors.white,
      );
      for (int i = 0; i < 25; i++) {
        c.drawRect(
          Rect.fromLTWH(
            (.54 + i * .012) * w,
            .85 * h,
            w * (i % 3 + 1) * .003,
            .06 * h,
          ),
          Paint(),
        );
      }
    });
    c.drawRect(
      cover,
      Paint()..color = Colors.black.withValues(alpha: .18 * cs.abs()),
    );
    cache.paper.binding(c, cover, b);
    if (b.opacity < .999) {
      c.drawRect(
        cover,
        Paint()..color = cache.background.withValues(alpha: 1 - b.opacity),
      );
    }
    c.restore();
  }

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.clipRect(Offset.zero & size);
    c.translate(stage.origin.dx, stage.origin.dy);
    if (shape != null) {
      drawBook(c, shape!);
      c.restore();
      return;
    }
    for (final book in stage.shapes) {
      shadow(c, book);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Art old) => true;
}

class _Finish extends CustomPainter {
  _Finish(this.b, this.background, this.cache);
  final _CoverCache cache;
  final Color background;
  final Form3D b;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()..color = Colors.black.withValues(alpha: .18 * b.cosine.abs()),
    );
    cache.paper.binding(canvas, rect, b);
    if (b.opacity < .999) {
      canvas.drawRect(
        rect,
        Paint()..color = background.withValues(alpha: 1 - b.opacity),
      );
    }
  }

  @override
  bool shouldRepaint(_Finish old) =>
      old.b.angle != b.angle ||
      old.b.opacity != b.opacity ||
      old.background != background;
}

// 以固定的物理像素解码。放大时只改变变换矩阵，不创建另一套图片缓存键。
Widget _scene(Stage scene, _CoverCache cache) {
  final width = cache.pixels / cache.density;
  final height = width / GtSize.coverAspectRatio;
  return Stack(
    fit: StackFit.expand,
    clipBehavior: Clip.none,
    children: [
      CustomPaint(painter: _Art(scene, cache, null)),
      for (final b in scene.shapes) ...[
        CustomPaint(painter: _Art(scene, cache, b)),
        if (b.facing)
          Positioned(
            key: ValueKey(b.book.id),
            left: scene.origin.dx,
            top: scene.origin.dy,
            width: width,
            height: height,
            child: Transform(
              transform: b.projection()
                ..scaleByDouble(b.w / width, b.h / height, 1, 1),
              transformHitTests: false,
              child: CustomPaint(
                foregroundPainter: _Finish(b, cache.background, cache),
                child: cache.face(b.book),
              ),
            ),
          ),
      ],
    ],
  );
}
