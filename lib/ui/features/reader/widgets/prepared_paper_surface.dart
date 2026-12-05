part of 'prepared_page.dart';

/// 同一张纸给静态页、动画页叠和系统栏提供底图。只读取准备好的图片，
/// 不含文字、书签或信息行。双页共用一张阅读背景，各半页再叠自己的章背景。
class PaperSurface {
  const PaperSurface(
    this.size,
    this.theme,
    this.image,
    this.edges, {
    this.left,
    this.right,
    this.spread = false,
  });
  final Size size;
  final ReadingTheme theme;
  final ui.Image? image;
  final bool edges, spread;
  final PreparedPage? left, right;
  Rect get paper => readingPaperBounds(size, edges: edges, spread: spread);
  bool get hasDecoration =>
      image != null ||
      left?.page.cssBackground != null ||
      right?.page.cssBackground != null;

  Object? _chapterKey(PreparedPage? leaf) {
    final box = leaf?.page.cssBackground;
    if (leaf == null || box == null) return null;
    final path = box.backgroundImage?.path;
    return (box, path == null ? true : leaf._images[path] != null);
  }

  Object get _key => (
    theme.background,
    theme.texture?.sampleKey,
    paper.size,
    spread,
    _chapterKey(left),
    _chapterKey(right),
  );
  PaperBarColors get _solid =>
      (top: theme.background, bottom: theme.background);
  PaperBarColors? get _simple {
    if (!hasDecoration || paper.isEmpty) return _solid;
    if (left?.page.cssBackground == null && right?.page.cssBackground == null) {
      return theme.texture?.barBands?.colors(theme.background, size.height);
    }
    return null;
  }

  PaperBarColors? colors(PaperBarCache cache) => _simple ?? cache.ready(_key);
  Future<PaperBarColors> prepareColors(PaperBarCache cache) {
    final known = colors(cache);
    return known == null
        ? cache.prepare(_key, paper, paint)
        : Future.value(known);
  }

  void paintBase(Canvas canvas) => paintReadingBackground(
    canvas,
    paper.size,
    theme.background,
    image,
    origin: paper.topLeft,
  );

  void _chapter(Canvas canvas, bool rightSide) {
    final leaf = rightSide ? right ?? left : left;
    if (leaf?.page.cssBackground == null) return;
    if (!spread) {
      leaf!.paintChapterPaper(canvas, paper);
      return;
    }
    final half = Size(size.width / 2, size.height);
    canvas.save();
    if (rightSide) canvas.translate(half.width, 0);
    leaf!.paintChapterPaper(
      canvas,
      spreadLeafBounds(half, rightSide ? 1 : 0, edges: edges),
    );
    canvas.restore();
  }

  void paint(Canvas canvas) {
    paintBase(canvas);
    _chapter(canvas, false);
    if (spread) _chapter(canvas, true);
  }

  void paintEdge(Canvas canvas, bool leftEdge) {
    paintReadingEdge(canvas, paper, leftEdge, theme.background, image);
    _chapter(canvas, spread && !leftEdge);
  }
}

extension PreparedPaperSurface on PreparedPage {
  /// 翻页和信息行重画可以直接重放这份装饰，不重新裁六层或配置书内背景。
  void paintEdges(Canvas canvas, PaperSurface surface) {
    final key = (surface.size, surface.theme, surface.spread, surface.right);
    if (_edgeKey != key) {
      final recorder = ui.PictureRecorder();
      paintBookPaper(
        Canvas(recorder),
        surface.size,
        surface.theme.background,
        spread: surface.spread,
        paintPaper: false,
        edgePaper: surface.hasDecoration ? surface.paintEdge : null,
      );
      _edgePicture?.dispose();
      _edgePicture = recorder.endRecording();
      _edgeKey = key;
    }
    canvas.drawPicture(_edgePicture!);
  }

  PaperSurface surfaceFor(PageCanvas appearance) => PaperSurface(
    appearance.barViewport!,
    appearance.theme,
    identical(appearance.theme.texture, page.theme.texture)
        ? backgroundImage
        : appearance.theme.texture?.image,
    appearance.information?.bookEdges ?? false,
    left: this,
  );
  bool hasBarColors(PageCanvas appearance) =>
      appearance.barCache == null ||
      surfaceFor(appearance).colors(appearance.barCache!) != null;
}
