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
  // h 保留印刷时的高度，避免每帧因侧书变矮重新生成书脊和封底贴图。
  final double heightScale, lean;
  final double _sinLean, _cosLean, _pivot;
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
    double center, {
    required this.heightScale,
    required this.lean,
  }) : _sinLean = sin(lean),
       _cosLean = cos(lean),
       _pivot = lean.sign * t / 2,
       sine = sin(angle),
       cosine = cos(angle) {
    x = center * (1 - depth / lens) + w * sine / 2;
    for (int pass = 0; pass < 2; pass++) {
      x += (center - _baseCenter()) * (1 - depth / lens);
    }
  }
  // u 沿厚度，v 从书脊指向书口。以靠外的底棱为轴，外棱始终贴地。
  // 保留透视分母，使纸页、点击路径与整面贴图共用同一次空间变换。
  (double, double, double) _project(double u, double v, double y) {
    final du = u - _pivot, height = y * heightScale;
    final across = _pivot + du * _cosLean + height * _sinLean;
    final up = height * _cosLean - du * _sinLean;
    final d = lens - depth + across * sine + v * cosine;
    return (
      (x + across * cosine - v * sine) * lens,
      (eye - up) * lens - eye * d,
      d,
    );
  }

  Offset at(double u, double v, [double y = 0]) {
    final (px, py, d) = _project(u, v, y);
    return Offset(px / d, py / d);
  }

  double _baseCenter() {
    // 先用直立时的底面定位书位，再外倾，与预览的转轴位置一致。
    double horizontal(double u, double v) =>
        (x + u * cosine - v * sine) *
        lens /
        (lens - depth + u * sine + v * cosine);
    final a = horizontal(-t / 2, 0),
        b = horizontal(t / 2, 0),
        c = horizontal(t / 2, w),
        d = horizontal(-t / 2, w);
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
  // 用贴图原点和横纵两个方向上的点构造投影。书脊的原点在上沿中间，
  // 封面和封底的原点在各自左上角，书转过来时封底自然反向取点。
  Matrix4 projection({bool forSpine = false}) {
    final u = forSpine ? 0.0 : (facing ? t / 2 : -t / 2);
    final v = forSpine || facing ? 0.0 : w;
    final (ox, oy, od) = _project(u, v, h);
    final (rx, ry, rd) = forSpine
        ? _project(t / 2, 0, h)
        : _project(u, w - v, h);
    final (bx, by, bd) = _project(u, v, 0);
    final dx = (forSpine ? t / 2 : w) * od, dy = h * od;
    return Matrix4.zero()
      ..setEntry(0, 0, (rx - ox) / dx)
      ..setEntry(0, 1, (bx - ox) / dy)
      ..setEntry(0, 3, ox / od)
      ..setEntry(1, 0, (ry - oy) / dx)
      ..setEntry(1, 1, (by - oy) / dy)
      ..setEntry(1, 3, oy / od)
      ..setEntry(2, 2, 1)
      ..setEntry(3, 0, (rd - od) / dx)
      ..setEntry(3, 1, (bd - od) / dy)
      ..setEntry(3, 3, 1);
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
    // 只收窄两端书位的范围，不改变中央封面的大小、镜头和滑动步长。
    final slots = phone
        ? 3
        : ((min(limit * .64, H * 1.36) - half) / pitch).round().clamp(
            limit < H * 1.10 ? 2 : 3,
            5,
          );
    final reach = min(limit, half + (slots + .86) * pitch);
    final fadeWidth = min(.86 * pitch, 2 * (limit - reach));
    // 每个书籍索引只分配一个位置。远端换边发生在半格处，先向后退并淡出。
    final radius = ((limit - half) / pitch).ceil();
    // 末个书位仍需可读。只有越过这个位置才把其余 90% 的不透明度淡完。
    final lastEdge = max(.73, (half + (radius - 1) * pitch) / limit);
    final left = (n - 1) ~/ 2, right = n - 1 - left;
    final visibleRadius = min(radius, slots + 1);
    final first = n == 2 ? 0 : max(-visibleRadius, f.round() - left);
    final last = n == 2 ? 1 : min(visibleRadius + 1, f.round() + right);
    for (int k = first; k <= last; k++) {
      final away = k - f;
      final rawX =
          away * pitch +
          half *
              (1 + focus * .24) *
              (k.sign * (1 - travel) + (k - 1).sign * travel);
      // 两本书共享同一对位置，反向拖动时沿同一条轨迹返回，不复制另一侧的书。
      final cx = n == 2 && a.isOdd ? -rawX : rawX;
      final edge = cx.abs() / reach;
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
      // 有留白时在书架本身的边缘淡完，不让书脊在空白处突然消失。
      final outerFade = fadeWidth == 0
          ? 0.0
          : smooth(1 - (reach - cx.abs()) / fadeWidth);
      final opacity = 1 - max(max(edgeFade, wrap), outerFade);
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
      // 保留原有书底弧线，再按外倾预览加深远端、降低侧书。
      // side 和 edge2 在中央都归零，翻到正面时恢复书本原有尺寸。
      const previewEye = 485 * .352 * 3.76;
      const forward = 14 / (.831 * previewEye), back = 8 / (.939 * previewEye);
      final inner = 1 - edge2;
      final scale =
          1 / (1 + depth) +
          forward * inner * inner * side -
          back * edge2 * edge2 -
          .008 * side -
          .043 * edge2;
      final z = lens * (1 - 1 / scale);
      final heightScale = 1 - (.044 * side + .214 * edge2);
      final yaw = min(
        .028 + .1 * edge,
        max(.012, (pitch - thick - 5) / w - cx.abs() / lens),
      );
      final angle = cx.sign * yaw * (1 - turn) - asin(.9985 * turn);
      // 手机两端可用空间少，减小倾角并把书底向内收，给书顶留出空间。
      final progress = (away.abs() / slots).clamp(0.0, 1.2);
      final lean = cx.sign * (1 - turn) * (phone ? .135 : .175) * progress;
      final inset = H * lean * (phone ? .89 : .47);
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
          cx - inset,
          heightScale: heightScale,
          lean: lean,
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
