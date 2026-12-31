part of 'spine_shelf.dart';

double smooth(double v) {
  v = v.clamp(0, 1);
  return v * v * (3 - 2 * v);
}

class Form3D {
  final Book book;
  final int index;
  final double h, w, t, angle, depth, opacity, eye, lens;
  final double sine, cosine;
  double x = 0;
  Form3D(
    this.book,
    this.index,
    this.h,
    this.w,
    this.t,
    this.angle,
    this.depth,
    this.opacity,
    this.eye,
    this.lens,
    double center,
  ) : sine = sin(angle),
      cosine = cos(angle) {
    x = center * (1 - depth / lens) + w * sine / 2;
    for (int pass = 0; pass < 2; pass++) {
      x += (center - _baseCenter()) * (1 - depth / lens);
    }
  }
  // 局部横向是书脊厚度，纵深是书宽，所有书的底面高度为零。
  Offset at(double u, double v, [double y = 0, double dx = 0, double dz = 0]) {
    final s = lens / (lens - depth + u * sine + v * cosine + dz);
    return Offset((x + u * cosine - v * sine + dx) * s, (eye - y) * s - eye);
  }

  double _baseCenter() {
    final a = at(-t / 2, 0).dx,
        b = at(t / 2, 0).dx,
        c = at(t / 2, w).dx,
        d = at(-t / 2, w).dx;
    return (min(min(a, b), min(c, d)) + max(max(a, b), max(c, d))) * .5;
  }

  // 中心校正完成后，朝向、阴影和点击区域共用同一组角点。
  late final List<Offset> foot = [
    at(-t / 2, 0),
    at(t / 2, 0),
    at(t / 2, w),
    at(-t / 2, w),
  ];
  Path get base => Path()..addPolygon(foot, true);
  late final Path front = Path()
    ..addPolygon([foot[1], foot[2], at(t / 2, w, h), at(t / 2, 0, h)], true);
  late final Path spine = Path()
    ..addPolygon([foot[0], foot[1], at(t / 2, 0, h), at(-t / 2, 0, h)], true);
  late final Path rear = Path()
    ..addPolygon([foot[3], foot[0], at(-t / 2, 0, h), at(-t / 2, w, h)], true);
  Matrix4 projection() {
    final b = this;
    final u = b.facing ? t / 2 : -t / 2,
        dir = b.facing ? 1.0 : -1.0,
        start = b.facing ? 0.0 : w;
    final sn = sine, cs = cosine;
    final den = b.lens - b.depth + u * sn + start * cs;
    final m = Matrix4.zero()
      ..setEntry(0, 0, -sn * dir * b.lens / den)
      ..setEntry(0, 3, (b.x + u * cs - start * sn) * b.lens / den)
      ..setEntry(1, 0, -b.eye * cs * dir / den)
      ..setEntry(1, 1, b.lens / den)
      ..setEntry(1, 3, (b.eye - h) * b.lens / den - b.eye)
      ..setEntry(2, 2, 1)
      ..setEntry(3, 0, cs * dir / den)
      ..setEntry(3, 3, 1);

    return m;
  }

  bool get facing => foot[2].dx > foot[1].dx;
  bool contains(Offset p) =>
      spine.contains(p) || (facing ? front : rear).contains(p);
}

class Stage {
  final Size size;
  final List<Form3D> shapes = [];
  late final double step;
  late final int count;
  late final Offset origin;
  Stage(
    this.size,
    List<Book> items,
    double p, {
    double focus = 0,
    bool phone = false,
  }) {
    count = items.length;
    if (count == 0 || size.isEmpty) {
      origin = Offset.zero;
      step = 84;
      return;
    }
    final width = size.width,
        H = min(485.0, min(size.height * .795, width * .575));
    final limit = width / 2, half = H * (width < 620 ? .334 : .352);
    final pitch = min(
      H * (width < 620 ? .158 : .174),
      (width * .47 - half) / 2.5,
    );
    final gap = (size.height - H) * .28;
    final shift = phone ? (gap - 12).clamp(0.0, 10.0) : 0.0;
    origin = Offset(limit, size.height - gap + shift);
    step = max(84, H * .42);
    final a = p.floor(), f = p - a, travel = smooth(f);
    final n = items.length;
    // 每个书籍索引只分配一个位置。远端换边发生在半格处，先向后退并淡出。
    final radius = ((limit - half) / pitch).ceil();
    // 末个书位仍需可读。只有越过这个位置才把其余 90% 的不透明度淡完。
    final lastEdge = max(.73, (half + (radius - 1) * pitch) / limit);
    final left = (n - 1) ~/ 2, right = n - 1 - left;
    final first = n == 2 ? 0 : max(-radius, f.round() - left);
    final last = n == 2 ? 1 : min(radius + 1, f.round() + right);
    for (int k = first; k <= last; k++) {
      final away = k - f;
      final rawX =
          away * pitch +
          half *
              (1 + focus * .24) *
              (k.sign * (1 - travel) + (k - 1).sign * travel);
      // 两本书共享同一对位置，反向拖动时沿同一条轨迹返回，不复制另一侧的书。
      final cx = n == 2 && a.isOdd ? -rawX : rawX;
      final edge = cx.abs() / limit;
      if (edge >= 1) continue;

      // 65% 是整段弧线的幅度。离开中心即开始后退，淡出仍从 73% 开始。
      final edge2 = edge * edge;
      final edgeFade =
          .1 * smooth((edge - .73) / .27) +
          .9 * smooth((edge - lastEdge) / (1 - lastEdge));
      // 少书分组可能在屏内就要换边。取较大的进度，避免两次叠加导致突沉。
      final seam = min(away + left + .5, right + .5 - away);
      final wrap = n <= 2 ? 0.0 : 1 - smooth(seam / .48);
      if (wrap >= 1) continue;
      // 两条路径先比较进度再套用幅度，避免偶数分组某一侧在出屏前突然多退。
      final retreat = .65 * max(edge2, wrap);
      final opacity = 1 - max(edgeFade, wrap);
      final b = items[(a + k) % n];
      final primary = (a + k) == p.round();
      final zoom = primary
          ? 1 + focus * min(.29, (origin.dy - 5) / (H * bookHeight(b)) - 1)
          : 1.0;
      final h = H * bookHeight(b) * zoom, w = h * bookRatio(b);
      final thick = H * (.041 + .07 * log(1 + bookAmount(b) / 18) / log(50));
      final turn = k == 1
          ? travel
          : k == 0
          ? 1 - travel
          : 0.0;
      final lens = max(half * 22, limit * 7.8);
      final side = (1 - turn) * (1 - turn);
      final depth =
          .16 * retreat + .072 * side + .126 * (1 - sqrt(1 - .55 * edge2));
      // 按确认的宽屏预览校准书底位置：首本向前 14px，末本后退 8px。
      // .831 和 .939 是两处的曲线权重。先换为投影比例，再反算深度，
      // 让不同屏幕随书高缩放，转到正面时沿原转向进度收回前移量。
      const previewEye = 485 * .352 * 3.76;
      const forward = 14 / (.831 * previewEye), back = 8 / (.939 * previewEye);
      final inner = 1 - edge2;
      final scale =
          1 / (1 + depth) +
          forward * inner * inner * side -
          back * edge2 * edge2;
      final z = lens * (1 - 1 / scale);
      final yaw = min(
        .028 + .1 * edge,
        max(.012, (pitch - thick - 5) / w - cx.abs() / lens),
      );
      final angle = cx.sign * yaw * (1 - turn) - asin(.9985 * turn);
      shapes.add(
        Form3D(
          b,
          a + k,
          h,
          w,
          thick,
          angle,
          z,
          opacity * (primary ? 1 : 1 - .65 * focus),
          half * 3.76,
          lens,
          cx,
        ),
      );
    }
    shapes.sort((l, r) => l.depth.compareTo(r.depth));
  }
}

double bookHeight(Book b) => .755 + .25 * (1 - exp(-b.title.length / 10));
double bookRatio(Book b) {
  final w = b.coverWidth, h = b.coverHeight;
  return w == null || h == null || h <= 0 || b.coverChoice != null
      ? .705
      : (w / h).clamp(.58, .76);
}

// 图片书、未统计字数的书退回用文件大小估算厚度。
double bookAmount(Book b) =>
    (b.textLength > 0 ? b.textLength / 10000 : b.sizeBytes / 160000)
        .clamp(1, 900)
        .toDouble();
