import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../../styles/style_box_value.dart';
import '../../styles/style_table.dart';
import '../../styles/style_value.dart';
import '../display_tree.dart';
import '../inline_image_source.dart';
import 'vertical_frames.dart' show rotateBookBox;
import '../box_size_resolver.dart';
import '../book_image_fit.dart';
import '../measured_block.dart';
import '../resolve_block_box.dart';

final _separatorName = RegExp(
  r'(?:sep(?:arator)?|divider|ornament|scene[_\-]?break|rule|fen(?:wen|ge)xian|花线|分隔线)',
  caseSensitive: false,
);
final _contentName = RegExp(
  r'(?:formula|math|equation|chart|panorama|photo|banner|gallery|logo|figure|diagram|caption|地图|公式|示意|全景|插图)',
  caseSensitive: false,
);

bool isVerticalDivider({
  required double ratio,
  required String path,
  required String? alt,
  required bool centered,
  required bool repeated,
}) {
  if (ratio < 3.5 ||
      path.toLowerCase().endsWith('.svg') ||
      _contentName.hasMatch('$path $alt')) {
    return false;
  }
  final label = alt?.trim().toLowerCase() ?? '';
  if (_separatorName.hasMatch('$path $label')) return true;
  if (label.isNotEmpty && label != 'alt' && label != 'image') return false;
  return centered && (ratio >= 10 || repeated && ratio >= 3.5);
}

enum VerticalImageSide { top, bottom, right, left, inline }

class VerticalFigure {
  const VerticalFigure(
    this.block,
    this.side,
    this.size, {
    this.outer = EdgeInsets.zero,
    this.align,
    this.lift = 0,
  });
  // 行内图的 size 是含边距的占位。绘制、选图和脚注点击只用内部图像。
  final EdgeInsets outer;
  final String? align;
  final double lift;
  VerticalFigure resized(Size value) => VerticalFigure(
    block,
    side,
    value,
    outer: outer,
    align: align,
    lift: lift,
  );
  Rect contentIn(Rect area) {
    if (outer == EdgeInsets.zero) return area;
    final room = outer.deflateRect(area);
    if (room.isEmpty) return area;
    final original = block.imageSize!;
    final fit = math.min(
      room.width / original.width,
      room.height / original.height,
    );
    return Rect.fromCenter(
      center: room.center,
      width: original.width * fit,
      height: original.height * fit,
    );
  }

  final MeasuredBlock block;
  final VerticalImageSide side;
  final Size size;

  // 与 paintImageBox 的物理边一致。图片保持正向，只对图像内容做等比缩放。
  EdgeInsets get insets {
    final b = block.box;
    return b == null
        ? EdgeInsets.zero
        : EdgeInsets.fromLTRB(
            b.insetLeft,
            b.insetTop,
            b.insetRight,
            b.insetBottom,
          );
  }
}

VerticalFigure verticalFigure({
  required ContentBlock block,
  required int sourceIndex,
  required DisplayTree tree,
  required StyleTable? styles,
  required Size viewport,
  required double fontSize,
  required bool authoredVertical,
  required bool standalone,
  InlineImage? inline,
  bool table = false,
  bool allowDecoration = true,
  bool repeated = false,
  double? parentInlineExtent,
  double? containerWidth,
}) {
  final styleId = inline?.styleId ?? block.styleId;
  final style = styles?[styleId ?? 0];
  final chain = tree.source?.chainOfBlock(sourceIndex) ?? const [];
  final wrapper = chain.reversed
      .where((e) => e.tag != 'img')
      .map((e) => styles?[e.styleId ?? 0])
      .where((s) => s?.block.float != null && s!.block.float != FloatSpec.none)
      .firstOrNull;
  final float =
      style?.block.float ?? (inline == null ? wrapper?.block.float : null);
  final side = switch (float) {
    FloatSpec.inlineStart => VerticalImageSide.top,
    FloatSpec.inlineEnd => VerticalImageSide.bottom,
    FloatSpec.left =>
      authoredVertical ? VerticalImageSide.left : VerticalImageSide.top,
    FloatSpec.right =>
      authoredVertical ? VerticalImageSide.right : VerticalImageSide.bottom,
    _ when inline != null => VerticalImageSide.inline,
    _ => VerticalImageSide.left,
  };
  final width = math.max(1, inline?.width ?? block.resourceWidth ?? 600);
  final height = math.max(1, inline?.height ?? block.resourceHeight ?? 800);
  final turn =
      allowDecoration &&
      !authoredVertical &&
      !standalone &&
      inline == null &&
      !table &&
      side == VerticalImageSide.left &&
      width / height >= 3.5 &&
      (!tree.galleryCaptions.containsKey(block.id) ||
          _separatorName.hasMatch(block.resourcePath ?? '')) &&
      !chain.any((e) => e.isLink || e.tag == 'figure') &&
      isVerticalDivider(
        ratio: width / height,
        path: block.resourcePath ?? '',
        alt: block.alt,
        repeated: repeated,
        centered: chain.any(
          (e) => styles?[e.styleId ?? 0].block.textAlign?.name == 'center',
        ),
      );
  // 浮动图和分隔图的尺寸沿列高解析。普通图保持正向，宽度取实际父框。
  if (!turn &&
      side == VerticalImageSide.left &&
      containerWidth != null &&
      !standalone) {
    viewport = Size(
      math.max(1, math.min(viewport.width, containerWidth)),
      viewport.height,
    );
  }
  final context = LengthContext(
    fontSize: fontSize,
    rootFontSize: fontSize,
    reference: turn ? viewport.height : viewport.width,
    viewportWidth: viewport.width,
    viewportHeight: viewport.height,
  );
  final wraps =
      side == VerticalImageSide.top || side == VerticalImageSide.bottom;
  final inlineFlow = side == VerticalImageSide.inline;
  final specified = style?.size.width ?? wrapper?.size.width;
  final specifiedHeight = style?.size.height;
  final limit = style?.size.maxWidth;
  var naturalWidth = specified != null && !specified.isAuto
      ? specified.resolve(context)
      : specifiedHeight != null && !specifiedHeight.isAuto
      ? specifiedHeight.resolve(context) * width / height
      : inlineFlow && !table
      ? math.min(width.toDouble(), fontSize * 1.15)
      : width.toDouble();
  // 转向后，外层浮框的原宽度落在列高方向。子图百分比相对外框，像素仍直立。
  final outer = wrapper?.size.width;
  if (wraps &&
      !authoredVertical &&
      inline == null &&
      outer != null &&
      !outer.isAuto) {
    double resolve(Length length, double reference) => length.resolve(
      LengthContext(
        fontSize: fontSize,
        rootFontSize: fontSize,
        reference: reference,
        viewportWidth: viewport.width,
        viewportHeight: viewport.height,
      ),
    );
    final extent = resolve(outer, parentInlineExtent ?? viewport.height);
    final child = style?.size.width;
    final along = child == null || child.isAuto
        ? extent
        : resolve(child, extent);
    naturalWidth = math.min(extent, along) * width / height;
  }
  final maxWidth = table
      ? (limit == null || limit.isAuto
            ? double.infinity
            : limit.resolve(context))
      : math.min(
          limit == null || limit.isAuto
              ? viewport.width
              : limit.resolve(context),
          wraps ? viewport.width * .76 : viewport.width,
        );
  final maxHeight = table
      ? double.infinity
      : inlineFlow
      ? viewport.height
      : wraps
      ? viewport.height * .62
      : viewport.height;
  if (turn) {
    // 独立容器常用百分比控制分隔线长度，内部图片再取其 100%。
    var extent = viewport.height;
    for (final e in chain) {
      if (e.tag == 'img' ||
          e.firstBlock != sourceIndex ||
          e.lastBlock != sourceIndex) {
        continue;
      }
      final length = styles?[e.styleId ?? 0].size.width;
      if (length != null && !length.isAuto) {
        extent = length.resolve(
          LengthContext(
            fontSize: fontSize,
            rootFontSize: fontSize,
            reference: extent,
          ),
        );
      }
    }
    if (specified != null && !specified.isAuto) {
      naturalWidth = specified.resolve(
        LengthContext(
          fontSize: fontSize,
          rootFontSize: fontSize,
          reference: extent,
        ),
      );
    } else {
      naturalWidth = math.min(naturalWidth, extent);
    }
  }
  final scale = math.min(
    standalone ? double.infinity : math.max(1, naturalWidth) / width,
    turn
        ? math.min(viewport.height / width, viewport.width / height)
        : math.min(maxWidth / width, maxHeight / height),
  );
  var size =
      standalone &&
          tree.blockIndexById.length == 1 &&
          oversizedImagePage(style, viewport)
      ? containPageImage(Size(width.toDouble(), height.toDouble()), viewport)
      : turn
      ? Size(height * scale, width * scale)
      : Size(width * scale, height * scale);
  // 普通图片与横排按同一组 CSS 限制算内容框。浮图的宽度已经按父框转向。
  if (!standalone && !turn && style != null && style.size.hasDimensions) {
    final spec = style.size;
    final intrinsic = Size(width.toDouble(), height.toDouble());
    final sizing = BoxSizeResolver(
      context,
      spec,
      resolveBlockBox(style.box, context),
      parentHeight: viewport.height,
    );
    final base =
        wraps ||
            (inlineFlow &&
                !table &&
                specified == null &&
                specifiedHeight == null)
        ? size
        : intrinsic;
    // 浮图仅指定一个方向时保留绕排可用范围，两个方向明确时按原书尺寸求解。
    final target =
        wraps &&
            (sizing.width.definite == null || sizing.height.definite == null)
        ? Size(
            sizing.width.constrain(size.width),
            sizing.height.constrain(size.height),
          )
        : sizing.image(base);
    if (target.width > 0 && target.height > 0) {
      size =
          target *
          math.min(
            1.0,
            math.min(maxWidth / target.width, maxHeight / target.height),
          );
    }
  }
  BlockBox? imageBox;
  if (inline == null && !table && styles != null) {
    for (final e in chain.reversed) {
      if (e.firstBlock != sourceIndex || e.lastBlock != sourceIndex) continue;
      final parent = styles[e.styleId ?? 0];
      if (!authoredVertical &&
          e.tag != 'img' &&
          parent.size.hasDimensions &&
          (parent.block.float == null ||
              parent.block.float == FloatSpec.none)) {
        continue;
      }
      final box = parent.box;
      if (e.tag != 'img' && box.shadow == null && box.border == null) continue;
      final candidate = resolveBlockBox(box, context);
      // 书中常用 img { border: 0 } 清掉浏览器默认线。这个空声明
      // 不能遮住单图外框上的边线和投影。
      if (candidate == null ||
          candidate.shadows.isEmpty &&
              candidate.borderTop +
                      candidate.borderBottom +
                      candidate.borderLeft +
                      candidate.borderRight ==
                  0 &&
              (candidate.background?.a ?? 0) == 0 &&
              candidate.backgroundImage == null) {
        continue;
      }
      imageBox = candidate;
      break;
    }
    if (imageBox == null && style != null) {
      imageBox = resolveBlockBox(style.box, context);
    }
  }
  var margin = EdgeInsets.zero;
  String? align;
  var lift = 0.0;
  if (inline != null && style != null) {
    final raw = resolveBlockBox(style.box, context);
    imageBox = raw == null || authoredVertical ? raw : rotateBookBox(raw);
    final m = style.block.margin?.resolve(context);
    if (m != null) {
      margin = authoredVertical
          ? EdgeInsets.fromLTRB(
              m.left ?? 0,
              m.top ?? 0,
              m.right ?? 0,
              m.bottom ?? 0,
            )
          : EdgeInsets.fromLTRB(
              m.bottom ?? 0,
              m.left ?? 0,
              m.top ?? 0,
              m.right ?? 0,
            );
    }
    if (inlineFlow && style.text.verticalAlign != null) {
      align = inlineImageAlignment(style);
      lift = switch (align) {
        'super' => fontSize * .4,
        'sub' => -fontSize * .25,
        _ => inlineBaselineLift(style, context, () => fontSize * 1.2),
      };
    }
  }
  final edges =
      margin +
      EdgeInsets.fromLTRB(
        imageBox?.insetLeft ?? 0,
        imageBox?.insetTop ?? 0,
        imageBox?.insetRight ?? 0,
        imageBox?.insetBottom ?? 0,
      );
  if (edges != EdgeInsets.zero && !standalone) {
    final w = math.max(1.0, viewport.width - edges.horizontal);
    final h = math.max(1.0, viewport.height - edges.vertical);
    size = size * math.min(1.0, math.min(w / size.width, h / size.height));
  }
  final insets = inline == null ? EdgeInsets.zero : edges;
  return VerticalFigure(
    MeasuredBlock(
      blockId: block.id,
      kind: BlockKind.image,
      imageSize: size,
      box: imageBox,
      imageFit: turn
          ? BookImageFit.divider(Size(width.toDouble(), height.toDouble()))
          : BookImageFit.of(style?.size.objectFit, width, height),
      resourcePath: inline?.resourcePath ?? block.resourcePath,
      alt: inline?.alt ?? block.alt,
      noteLink: inline?.noteLink ?? block.noteLink,
      altIsFootnote: inline?.altIsFootnote ?? block.altIsFootnote,
      height: size.height,
    ),
    side,
    Size(
      math.max(1, size.width + insets.horizontal),
      math.max(1, size.height + insets.vertical),
    ),
    outer: insets,
    align: align,
    lift: lift,
  );
}
