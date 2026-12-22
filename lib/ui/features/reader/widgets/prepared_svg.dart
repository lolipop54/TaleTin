part of 'prepared_page.dart';

typedef _FormulaKey = (String, Size, double, Color);

/// 快速来回翻时，整页已经移出窗口，公式还可以借用原像素。
/// 每个阅读窗口单独持有。只使用图片预算的余量，不保留整页或排版任务。
class PreparedFormulaImages {
  PreparedFormulaImages(int available) {
    limitTo(available);
  }
  static const _maxBytes = 2 * 1024 * 1024;
  final _images = <_FormulaKey, ImageInfo>{};
  int _limit = 0;
  int _bytes = 0;

  ImageInfo? _find(_FormulaKey key) {
    final image = _images.remove(key);
    if (image == null) return null;
    _images[key] = image;
    return image.clone();
  }

  void _remember(_FormulaKey key, ImageInfo image) {
    if (image.sizeBytes > _limit || _images.containsKey(key)) return;
    _images[key] = image.clone();
    _bytes += image.sizeBytes;
    _trim();
  }

  // 先让当前页和直接邻页使用原来的预算。切换章节清零后，
  // 即使上一次加载刚好完成，也无法把旧图放回已停用的缓存。
  void limitTo(int available) {
    _limit = available.clamp(0, _maxBytes);
    _trim();
  }

  void _trim() {
    while (_bytes > _limit || _images.length > 64) {
      final image = _images.remove(_images.keys.first)!;
      _bytes -= image.sizeBytes;
      image.dispose();
    }
  }

  int bytesOutside(Map<String, List<ui.Image>> pages) {
    var total = 0;
    for (final info in _images.values) {
      if (!pages.values.any((list) => list.any(info.image.isCloneOf))) {
        total += info.sizeBytes;
      }
    }
    return total;
  }
}

/// 当前页、邻页和动画首次同时加载同一张公式时，各自接收可独立释放的引用。
class _PendingFormula {
  _PendingFormula(this.result);

  final Future<ImageInfo?> result;
  int readers = 0;

  static final _pending = <_FormulaKey, _PendingFormula>{};

  static Future<ImageInfo?> load(
    File file,
    Size size,
    double ratio,
    Color ink,
    PreparedFormulaImages? formulas,
  ) async {
    final key = (file.path, size, ratio, ink);
    final ready = formulas?._find(key);
    if (ready != null) return ready;
    final request = _pending.putIfAbsent(
      key,
      () => _PendingFormula(_renderPageSvg(file, ratio, ink, size, null)),
    );
    request.readers++;
    try {
      final info = await request.result;
      if (info != null) formulas?._remember(key, info);
      // 最后一个读者接手原句柄，其余读者各持有一个独立引用。
      return request.readers == 1 ? info : info?.clone();
    } finally {
      if (--request.readers == 0) _pending.remove(key);
    }
  }
}

Future<ImageInfo?> _renderPageSvg(
  File file,
  double ratio,
  Color? formulaColor,
  Size? targetSize,
  Size? backgroundSize,
) async {
  try {
    final picture = await loadBookSvg(
      file,
      theme: formulaColor == null ? null : SvgTheme(currentColor: formulaColor),
    );
    final factor = backgroundSize == null
        ? 1.0
        : math.min(
            4096 / (math.max(picture.size.width, picture.size.height) * ratio),
            math.max(
              backgroundSize.width / picture.size.width,
              backgroundSize.height / picture.size.height,
            ),
          );
    final size = backgroundSize == null
        ? targetSize ?? picture.size
        : picture.size * factor;
    final recorder = ui.PictureRecorder();
    (Canvas(recorder)..scale(
          ratio * size.width / picture.size.width,
          ratio * size.height / picture.size.height,
        ))
        .drawPicture(picture.picture);
    final scaled = recorder.endRecording();
    try {
      return ImageInfo(
        image: scaled.toImageSync(
          (size.width * ratio).ceil(),
          (size.height * ratio).ceil(),
        ),
        scale: backgroundSize == null ? ratio : ratio * factor,
      );
    } finally {
      scaled.dispose();
      picture.picture.dispose();
    }
  } on Object catch (error, stack) {
    AppErrors.report(error, stack, operation: '正文图片加载失败', notify: false);
    traceTurn('image-error $error');
    return null;
  }
}
