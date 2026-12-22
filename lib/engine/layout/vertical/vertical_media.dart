import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../measured_block.dart';
import '../inline_image_source.dart';
import 'vertical_composer.dart';
import 'vertical_images.dart';
import 'vertical_page.dart';
import 'vertical_typesetting.dart';

/// 图片和已排好的公式共享一个不可拆的原文区间，由阅读器的图片层绘制。
class VerticalMediaInk extends VerticalInk {
  const VerticalMediaInk(this.figure, {this.block = false});
  final bool block;
  final VerticalFigure figure;
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {}
}

List<VerticalUnit> verticalMediaUnits(
  VerticalComposer composer,
  int index,
  double size,
  Size viewport, {
  required bool authoredVertical,
  required bool table,
}) {
  final block = composer.content.blocks[index];
  final units = composer.units(
    index,
    size,
    availableHeight: viewport.height,
    table: table,
  );
  final inserts = <VerticalUnit>[];
  for (final element in composer.formulas[index] ?? const []) {
    final f = composer.tree.formulas[element.id];
    if (f == null || composer.tree.hiddenElements.contains(element.id)) {
      continue;
    }
    final ranges = element.ranges.where((r) => r.block == index);
    final int start = ranges.first.start, end = ranges.last.end;
    if (start >= end) continue;
    final em = table
        ? size
        : math.min(
            size,
            math.min(viewport.width / f.width, viewport.height / f.height),
          );
    final extent = Size(f.width * em, f.height * em);
    final image = MeasuredBlock(
      blockId: block.id,
      kind: BlockKind.image,
      resourcePath: f.resource,
      imageSize: extent,
      height: extent.height,
    );
    inserts.add((
      text: '\ufffc',
      language: 'und',
      start: start,
      end: end,
      advance: extent.height,
      ink: VerticalMediaInk(
        VerticalFigure(image, VerticalImageSide.inline, extent),
      ),
    ));
  }
  final media = [
    ...block.inlineImages,
    if (block.kind == BlockKind.image && block.resourcePath != null)
      InlineImage(
        offset: 0,
        resourcePath: block.resourcePath!,
        width: block.resourceWidth,
        height: block.resourceHeight,
        noteLink: block.noteLink,
        alt: block.alt,
        altIsFootnote: block.altIsFootnote,
        styleId: block.styleId,
      ),
  ];
  final sources = block.inlineImages.isEmpty
      ? null
      : inlineImageSources(composer.tree, block, 0);
  for (final (i, image) in media.indexed) {
    // 和横排使用相同的元素序号。同一原文位置的两幅图可以只隐藏一幅。
    if (sources?.elementAtOrNull(i)?.hidden == true) continue;
    final picture = verticalFigure(
      block: block,
      sourceIndex: index,
      tree: composer.tree,
      styles: composer.styles,
      viewport: viewport,
      fontSize: size,
      authoredVertical: authoredVertical,
      standalone: false,
      inline: image,
      table: table,
    );
    final wrap =
        !table &&
        (picture.side == VerticalImageSide.top ||
            picture.side == VerticalImageSide.bottom);
    inserts.add((
      text: wrap ? '\n' : '\ufffc',
      language: 'und',
      start: image.offset,
      end: image.offset,
      advance: picture.size.height,
      ink: VerticalMediaInk(
        picture,
        block:
            !wrap &&
            composer.styles?[image.styleId ?? 0].block.display?.name == 'block',
      ),
    ));
    if (!wrap &&
        sources?.elementAtOrNull(i)?.breakAfter == true &&
        !units.any((u) => u.start == image.offset && u.text == '\n')) {
      inserts.add((
        text: '\n',
        language: 'und',
        start: image.offset,
        end: image.offset,
        advance: 0.0,
        ink: const _ImageBreak(),
      ));
    }
  }
  if (inserts.isEmpty) return units;
  inserts.sort((a, b) => a.start.compareTo(b.start));
  final result = <VerticalUnit>[];
  var cursor = 0;
  for (final media in inserts) {
    while (cursor < units.length && units[cursor].end <= media.start) {
      result.add(units[cursor++]);
    }
    result.add(media);
    while (cursor < units.length && units[cursor].start < media.end) {
      cursor++;
    }
  }
  result.addAll(units.skip(cursor));
  return result;
}

class _ImageBreak extends VerticalInk {
  const _ImageBreak();
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {}
}
