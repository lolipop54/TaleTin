enum ReadingProgressStyle { percentage, pages }

enum ImageViewingGesture { tap, longPress }

abstract final class PageTurnTiming {
  static const minMs = 200;
  static const maxMs = 950;
  static const stepMs = 10;
  static const defaultMs = 380;

  static int read(Object? value) =>
      value is int && value >= minMs && value <= maxMs && value % stepMs == 0
      ? value
      : defaultMs;
}

class ReadingControls {
  const ReadingControls({
    this.keepAwake = false,
    this.volumeKeys = false,
    this.swipeUpToExit = false,
    this.statusBar = true,
    this.navigationBar = true,
    this.imageViewingGesture = ImageViewingGesture.tap,
    this.archiveImageViewingGesture = ImageViewingGesture.longPress,
    this.pdfFixedViewMode = false,
    this.progressStyle = ReadingProgressStyle.percentage,
    this.pageTurnDurationMs = PageTurnTiming.defaultMs,
    this.leftTapNextPage = false,
    this.desktopEdgeContents = false,
    this.desktopContentsPinned = false,
    this.desktopShortcuts = const {},
  });
  final bool keepAwake, volumeKeys, swipeUpToExit, statusBar, navigationBar;

  /// 普通电子书的插图查看手势。
  final ImageViewingGesture imageViewingGesture;

  /// CBZ 和 ZIP 整页都是图片，默认保留轻点翻页和菜单操作。
  final ImageViewingGesture archiveImageViewingGesture;

  /// PDF 缩放后须确认视窗，才继续翻页或滚动。
  final bool pdfFixedViewMode;
  final ReadingProgressStyle progressStyle;
  final int pageTurnDurationMs;
  final bool leftTapNextPage;
  final bool desktopEdgeContents, desktopContentsPinned;
  final Map<String, int> desktopShortcuts;
}

abstract interface class ReadingControlsRepository {
  Future<ReadingControls> load();
  Future<void> save(ReadingControls value);
}
