import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../block_measure.dart';
import '../layout_options.dart';
import '../measured_block.dart';
import '../resolve_block_box.dart';
import '../../styles/style_value.dart';
import 'vertical_composer.dart';
import 'vertical_page.dart';

/// 复用横排的原文分行和富文本绘制。每行仍对应一个连续的原文区间，
/// 选文命中通过同一个 painter 取字框，不能按等宽字符估算代码位置。
class HorizontalLineInk extends VerticalTextInk {
  HorizontalLineInk(this.measured, this.line, this.scaler, this.spacing)
    : super(
        measured.text.substring(
          measured.lines[line].start,
          measured.lines[line].end,
        ),
        measured.runStyles.first,
      );
  final MeasuredBlock measured;
  final int line;
  final TextScaler scaler;
  final double spacing;
  @override
  TextPainter painter(Color color) => measured.createSingleLinePainter(
    lineIndex: line,
    textScaler: scaler,
    color: color,
    letterSpacing: spacing,
  );
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    final p = painter(brush.color);
    try {
      canvas.save();
      canvas.translate(cell.left, cell.top);
      if (p.width > cell.width + .01) canvas.scale(cell.width / p.width, 1);
      p.paint(canvas, Offset.zero);
      canvas.restore();
    } finally {
      p.dispose();
    }
  }
}

class HorizontalRegion {
  HorizontalRegion(VerticalComposer composer, int index, this.width) {
    final block = composer.content.blocks[index];
    final options = composer.options;
    scaler = options.textScaler;
    final style = composer
        .styles?[composer.tree.authorStyleIdFor(index) ?? block.styleId ?? 0];
    final root = composer.fontSize;
    final size =
        style?.text.fontSize?.resolve(
          parentFontSize: root,
          rootFontSize: root,
        ) ??
        root;
    if (style != null) {
      box = resolveBlockBox(
        style.box,
        LengthContext(
          fontSize: size,
          rootFontSize: root,
          reference: width,
          viewportWidth: options.contentWidth,
          viewportHeight: options.contentHeight,
        ),
      );
    }
    final available = math.max(0.0, width - size * 2);
    final pad = (box?.insetLeft ?? 0) + (box?.insetRight ?? 0);
    final ratio = pad > available ? available / pad : 1.0;
    left = (box?.insetLeft ?? 0) * ratio;
    inner = math.max(1.0, width - pad * ratio);
    // 祖先和本块外框已由竖排页留位。flatNest 同横排单元格，只量净宽内的内容。
    final local = LayoutOptions(
      settings: options.settings,
      contentSize: Size(inner, options.contentHeight),
      textScaler: scaler,
      cssDark: options.cssDark,
      pageInk: options.pageInk,
      publicationFonts: options.publicationFonts,
    );
    measured = BlockMeasurer(
      local,
      displayTree: composer.tree,
      styleTable: composer.styles,
      flatNest: true,
    ).measure(block);
  }
  final double width;
  late final double left, inner;
  late final TextScaler scaler;
  BlockBox? box;
  late final MeasuredBlock measured;
  VerticalPiece piece(int i, Offset origin, double height) {
    final l = measured.lines[i];
    final w = measured.layoutWidth ?? inner;
    final dx = measured.horizontalOffset(i, w);
    final spacing = measured.justifySpacingFor(
      i,
      maxWidth: w,
      enabled: measured.justifiesLine(i),
      textScaler: scaler,
    );
    final ink = HorizontalLineInk(measured, i, scaler, spacing);
    final extent = math.min(
      math.max(0.0, w - dx),
      spacing > 0 ? w : math.max(0.0, l.width),
    );
    return (
      blockId: measured.blockId,
      start: math.max(0, l.start - measured.displayPrefixLength),
      end: math.max(0, l.end - measured.displayPrefixLength),
      gapBefore: 0.0,
      rect: Rect.fromLTWH(origin.dx + left + dx, origin.dy, extent, height),
      ink: ink,
    );
  }
}
