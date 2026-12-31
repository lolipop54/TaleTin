part of 'spine_shelf.dart';

// 只保留附近的封面组件和少量印刷文字，图片本身由 Flutter 的 ImageCache 管理。
class _CoverCache {
  _CoverCache(this.changed);
  final VoidCallback changed;
  // 两种柔影只在首次使用时生成，分别表示漫射投影和贴地的窄阴影。
  ui.Image? _shadow;
  PaperStock? _paper;
  PaperStock get paper => _paper ??= PaperStock();
  ui.Image get shadow => _shadow ??= _makeShadow();
  ui.Image _makeShadow() {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawOval(
      const Rect.fromLTWH(23, 18, 82, 28),
      Paint()
        ..color = const Color(0x24211a13)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    c.drawRect(
      const Rect.fromLTWH(12, 82, 104, 15),
      Paint()
        ..color = const Color(0x76211a13)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    final picture = rec.endRecording();
    final image = picture.toImageSync(128, 128);
    picture.dispose();
    return image;
  }

  final _inks = <Object, Color>{};
  final _faces = <Object, Widget>{};
  final _labels = <Object, ui.Image>{};
  int _labelBytes = 0;
  final _waiting = <Object, Book>{};
  final _priority = <Object, Book>{};
  Completer<void>? _ready;
  bool disposed = false, busy = false;
  late Color background;
  int pixels = 384;
  double density = 1;
  late String? Function(Book) path;
  Object key(Book b) => (
    b.id,
    b.coverChoice?.preset,
    b.coverChoice?.imagePath,
    b.coverPath,
    b.contentVersion,
  );
  Color ink(Book b) => _inks[key(b)] ?? CoverSpec.of(b.id).background;
  Color marker(Book b, Color text) {
    final color = ink(b);
    return (color.computeLuminance() - text.computeLuminance()).abs() > .35
        ? Color.lerp(color, text, .55)!
        : color;
  }

  void nearby(List<Book> books, int center, int radius) {
    if (disposed) return;
    _waiting.clear();
    final n = books.length;
    for (int i = 0; i < min(n, radius * 2 + 1); i++) {
      final b = books[(center + (i.isEven ? -i ~/ 2 : (i + 1) ~/ 2)) % n];
      final k = key(b);
      if (_inks.containsKey(k)) continue;
      _waiting[k] = b;
    }
    if (!busy) unawaited(_pump());
  }

  // 转场只能等屏幕里实际出现的书。默认封面已经有最终颜色，不需要排队。
  Future<void>? prepareVisible(List<Form3D> shapes) {
    for (final shape in shapes) {
      final b = shape.book;
      final k = key(b);
      if (_inks.containsKey(k)) continue;
      if (b.coverChoice?.preset == null && path(b) == null) continue;
      _priority[k] = b;
    }
    if (_priority.isEmpty) return null;
    final ready = _ready ??= Completer<void>();
    if (!busy) unawaited(_pump());
    return ready.future;
  }

  // 转场和滑动共用同一路取色。转场期间优先连续处理首屏，不逐本等下一帧。
  Future<void> _pump() async {
    busy = true;
    try {
      while (!disposed && (_priority.isNotEmpty || _waiting.isNotEmpty)) {
        final queue = _priority.isEmpty ? _waiting : _priority;
        final k = queue.keys.first;
        final b = queue.remove(k)!;
        if (_inks.containsKey(k)) continue;
        final fallback = CoverSpec.of(b.id).background;
        var color = fallback;
        try {
          color = await _readInk(b) ?? fallback;
        } catch (error, stack) {
          // 取色失败沿用默认色，不能让旧画面一直盖着新组。
          AppErrors.report(error, stack, operation: '书脊取色失败', notify: false);
        }
        if (disposed) return;
        if (_inks.length >= 128) _inks.remove(_inks.keys.first);
        _inks[k] = color;
        if (_ready != null) {
          // 正在预读的书也可能刚好被转场请求，不重复读取。
          _priority.remove(k);
          if (_priority.isNotEmpty) continue;
          _ready!.complete();
          _ready = null;
        } else if (color != fallback) {
          changed();
        }
        if (_waiting.isNotEmpty) await WidgetsBinding.instance.endOfFrame;
      }
    } finally {
      busy = false;
    }
  }

  Future<Color?> _readInk(Book b) async {
    final preset = b.coverChoice?.preset;
    if (preset != null) {
      await BookCoverResources.prepare();
      if (disposed) return null;
      return coverInk(BookCoverResources.images[preset]!);
    }
    final file = path(b);
    if (file == null) return null;
    final stream = BookCover.imageProvider(
      file,
      pixels,
      custom: b.coverChoice?.imagePath != null,
    ).resolve(ImageConfiguration.empty);
    final result = Completer<ImageInfo?>();
    final listener = ImageStreamListener(
      (img, sync) {
        if (!result.isCompleted) {
          result.complete(img);
        } else {
          img.dispose();
        }
      },
      onError: (Object error, StackTrace? stack) {
        if (!result.isCompleted) result.complete(null);
      },
    );
    stream.addListener(listener);
    final img = await result.future;
    stream.removeListener(listener);
    if (img == null) return null;
    try {
      if (disposed) return null;
      return await coverInk(img.image);
    } finally {
      img.dispose();
    }
  }

  Widget face(Book b) {
    final k = (
      key(b),
      b.title,
      b.author,
      b.coverChoice?.hideText,
      pixels,
      density,
      b.isPinned,
    );
    if (_faces.length >= 40 && !_faces.containsKey(k)) {
      _faces.remove(_faces.keys.first);
    }
    return _faces.putIfAbsent(
      k,
      () => RepaintBoundary(
        child: BookCover(
          bookId: b.id,
          title: b.title,
          author: b.author,
          imagePath: path(b),
          choice: b.coverChoice,
          radius: 0,
          displayWidth: pixels / density,
          pinned: b.isPinned,
        ),
      ),
    );
  }

  // Picture 只存绘制指令。透视变换下重放时每个字和每根条码仍要单独画。
  // 保留印好的像素，相同书脊在滑动中只需投影一次。窄书脊多采样以保留细笔画。
  void printOn(
    Canvas c,
    Object key,
    Rect rect,
    void Function(Canvas) paint, {
    bool spine = false,
  }) {
    final ratio = spine ? (density * 1.5).clamp(2.0, 4.0) : 1.0;
    final width = (rect.width * ratio).ceil();
    final height = (rect.height * ratio).ceil();
    final k = (key, width, height);
    var image = _labels.remove(k);
    if (image == null) {
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec)
        ..scale(width / rect.width, height / rect.height)
        ..translate(-rect.left, -rect.top);
      paint(canvas);
      final picture = rec.endRecording();
      image = picture.toImageSync(width, height);
      picture.dispose();
      _labelBytes += width * height * 4;
      while (_labels.isNotEmpty &&
          (_labelBytes > 24 * 1024 * 1024 || _labels.length >= 96)) {
        final old = _labels.remove(_labels.keys.first)!;
        _labelBytes -= old.width * old.height * 4;
        old.dispose();
      }
    }
    _labels[k] = image;
    c.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      rect,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  void dispose() {
    disposed = true;
    _shadow?.dispose();
    _paper?.dispose();
    _priority.clear();
    _ready?.complete();
    _ready = null;
    _waiting.clear();
    for (final p in _labels.values) {
      p.dispose();
    }
    _labels.clear();
    _faces.clear();
  }
}
