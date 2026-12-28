part of 'scroll_chapter.dart';

/// 可见单元的几何发生变化时，沿用原文坐标恢复位置。
extension _ScrollViewportPosition on ScrollChapter {
  String _viewportKey(double y) {
    final index = cellAt(y), cell = cells[index];
    // 换版后即使旧分页缓存全部作废，只要重新测出的可见单元位置和尺寸一致，
    // 仍可恢复图内的原处。浮动框或前文实际改变时才回到原文字位。
    return '$_viewportLayout|${cell.block.id}|${starts[index]}|${cell.height}|${cell.textTop}';
  }

  Locator _withViewport(Locator point, double y) {
    if (_viewportLayout == null || cells.isEmpty) return point;
    return point.copyWith(scrollViewport: (layout: _viewportKey(y), y: y));
  }

  /// 一张高图或段间空白可以占半屏，单靠块号和字位只能回到其上沿。
  /// 用原文再核对一次，同一排版且仍是这个落点才重用格内的像素位置。
  double _viewportOffsetOf(Locator point, {required bool chapterOpening}) {
    if (chapterOpening && point.utf16Offset == 0) {
      final opening = publicationArtworkHeading(content, point.blockId);
      if (opening != null && opening.heading.id == point.blockId) {
        return offsetOf(point.copyWith(blockId: opening.image.id));
      }
    }
    final saved = point.scrollViewport;
    if (saved != null &&
        _viewportLayout != null &&
        cells.isNotEmpty &&
        saved.y >= 0 &&
        saved.y <= height &&
        saved.layout == _viewportKey(saved.y)) {
      final mapper = LocatorMapper(
        bookId: point.bookId,
        contentVersion: point.contentVersion,
        chapterId: content.chapterId,
      );
      if (anchorAt(saved.y, mapper, landing: point).samePosition(point)) {
        return saved.y;
      }
    }
    return offsetOf(point);
  }
}
