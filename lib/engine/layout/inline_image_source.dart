import '../styles/computed_style.dart';
import '../styles/style_box_value.dart';
import '../styles/style_value.dart';
import '../../domain/models/book_document.dart';
import '../../domain/models/display_source_index.dart';
import 'display_tree.dart';

/// 同一原文偏移可能对应多张图。按来源顺序匹配，并保留图片与下一张图之间的显式换行。
List<({DisplayElement? element, bool breakAfter, bool hidden})>
inlineImageSources(
  DisplayTree? displayTree,
  ContentBlock block,
  int sourceOffset,
) {
  final blockIndex = displayTree?.blockIndexById[block.id];
  final sourceElements = displayTree?.source?.elements;
  (DisplayElement, int?)? sourceOfImage(int imageIndex) {
    if (blockIndex == null || sourceElements == null) return null;
    final offset = block.inlineImages[imageIndex].offset;
    final candidates = sourceElements
        .where(
          (e) =>
              e.role == 'image' &&
              e.ranges.any(
                (r) =>
                    r.block == blockIndex && r.start == offset + sourceOffset,
              ),
        )
        .toList();
    final occurrence = block.inlineImages
        .take(imageIndex)
        .where((image) => image.offset == offset)
        .length;
    if (occurrence >= candidates.length) return null;
    final next = occurrence + 1 < candidates.length
        ? candidates[occurrence + 1].nodeId
        : null;
    return (candidates[occurrence], next);
  }

  final imageSources = [
    for (var i = 0; i < block.inlineImages.length; i++) sourceOfImage(i),
  ];
  bool breakAfterImage(int imageIndex) {
    final source = imageSources[imageIndex];
    if (source == null) return false;
    final (image, next) = source;
    final offset = block.inlineImages[imageIndex].offset + sourceOffset;
    // 图片后的br可能没有保留文字占位，但来源树仍保存它的位置和DOM顺序。
    // 只恢复显示断行，不插入正文字符，也不改变章节长度或Locator。
    return sourceElements!.any(
      (e) =>
          e.tag == 'br' &&
          e.anchor == blockIndex &&
          e.anchorOffset == offset &&
          displayTree?.hiddenElements.contains(e.id) != true &&
          e.nodeId > image.nodeId &&
          (next == null || e.nodeId < next),
    );
  }

  return [
    for (int i = 0; i < imageSources.length; i++)
      (
        element: imageSources[i]?.$1,
        breakAfter: breakAfterImage(i),
        hidden:
            displayTree?.hiddenElements.contains(imageSources[i]?.$1.id) ==
            true,
      ),
  ];
}

String inlineImageAlignment(ComputedStyle? style) {
  final align = style?.text.verticalAlign;
  return align is VerticalAlignKeyword ? align.keyword : 'baseline';
}

double inlineBaselineLift(
  ComputedStyle style,
  LengthContext context,
  double Function() normalHeight,
) {
  final align = style.text.verticalAlign;
  if (align is! VerticalAlignLength) return 0;
  final length = align.length;
  if (length is! PercentLength) return length.resolve(context);
  final line =
      style.text.lineHeight?.resolvePx(
        fontSize: context.fontSize,
        rootFontSize: context.rootFontSize,
      ) ??
      normalHeight();
  return length.resolve(context.copyWith(reference: line));
}
