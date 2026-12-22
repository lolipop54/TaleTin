import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../../styles/style_value.dart';
import '../../styles/style_box_value.dart' show BoxSizingSpec, FloatSpec;
import '../measured_block.dart';
import '../vertical_margins.dart';
import '../book_image_fit.dart';
import '../resolve_block_box.dart';
import 'vertical_composer.dart';
import 'vertical_page.dart';
import 'vertical_horizontal.dart';

import 'vertical_book_box.dart';
export 'vertical_book_box.dart';

typedef _Layer = ({
  int id,
  BlockBox box,
  bool first,
  bool last,
  double top,
  double bottom,
  double leading,
  double trailing,
});

/// 一段只解析一次父级路径。分页时边框按本段在本页实际占用的宽度截取。
class VerticalFlow {
  VerticalFlow(
    VerticalComposer composer,
    int index,
    Size band, {
    required bool rotate,
    required bool local,
    int? tableEnd,
    int? captionEnd,
    int? stopAt,
    (int, int)? range,
  }) {
    final tree = composer.tree;
    final block = composer.content.blocks[index];
    final styles = composer.styles;
    if (styles == null) {
      bodySpacing =
          range == null &&
          !local &&
          tableEnd == null &&
          block.kind == BlockKind.paragraph;
      return;
    }
    final root = composer.fontSize;
    final owner = tree.source?.ownerOfBlock(index)?.id;
    // 正文左右的段间空隙由阅读设置给出，保留容器、缩进和局部样式。
    final ownStyle = styles[tree.authorStyleIdFor(index) ?? block.styleId ?? 0];
    if (block.kind == BlockKind.image &&
        composer.content.blocks.length == 1 &&
        oversizedImagePage(styles[block.styleId ?? 0], band)) {
      return;
    }
    final align = ownStyle.block.textAlign?.name;
    bodySpacing =
        !local &&
        tableEnd == null &&
        block.kind == BlockKind.paragraph &&
        !tree.legends.containsKey(index) &&
        align != 'center' &&
        align != 'end' &&
        align != 'right' &&
        block.breaks.isEmpty &&
        !block.runs.any((r) => r.text.contains('\n')) &&
        !composer.captionIds.contains(block.id);
    // 外边距在两个边框之间合并。遇到边框或内边距，内侧另起一组。
    var startOpen = true, endOpen = true;
    var head = const VerticalMargin.zero(), tail = const VerticalMargin.zero();
    double requiredWidth = 0;
    void add(
      int id,
      int? sid,
      bool first,
      bool last, {
      bool own = false,
      bool endsWithCaption = false,
    }) {
      final style = styles[sid ?? 0];
      final margin = style.block.margin;
      if (style.box.isEmpty && margin == null && !style.size.hasDimensions) {
        return;
      }
      final size =
          style.text.fontSize?.resolve(
            parentFontSize: root,
            rootFontSize: root,
          ) ??
          root;
      final context = LengthContext(
        fontSize: size,
        rootFontSize: root,
        reference: math.max(1.0, band.height - top - bottom),
        viewportWidth: band.width,
        viewportHeight: band.height,
      );
      double px(Length? x) =>
          x == null || x.isAuto ? 0 : math.max(0.0, x.resolve(context));
      double signed(Length? x) =>
          x == null || x.isAuto ? 0 : x.resolve(context);
      final before = signed(
        rotate || local && own ? margin?.top : margin?.right,
      );
      final after = signed(
        rotate || local && own ? margin?.bottom : margin?.left,
      );
      if (!(own && bodySpacing)) {
        if (first) {
          final joined = head.join(VerticalMargin.of(before));
          leading += joined.extent - head.extent;
          head = joined;
          if (startOpen) beforeMargin = head;
        }
        if (last) {
          final joined = tail.join(VerticalMargin.of(after));
          trailing += joined.extent - tail.extent;
          tail = joined;
          if (endOpen) afterMargin = tail;
        }
      }
      if (!(local && own)) {
        // 负边距可抵消外框的内边距，让角标贴住边框。只在版心处截断。
        top = math.max(0, top + signed(rotate ? margin?.left : margin?.top));
        bottom = math.max(
          0,
          bottom + signed(rotate ? margin?.right : margin?.bottom),
        );
      }
      // 明确限宽或限高的父框独立占位。只有图片自己的框和无尺寸的
      // 装饰外框贴图绘制，否则父框的 100% 高会被错当成图片尺寸。
      final imageContainer =
          block.kind == BlockKind.image &&
          rotate &&
          // 浮动组合的百分比由图片绕排计算，不能再压缩一次父框。
          (style.block.float == null || style.block.float == FloatSpec.none) &&
          style.size.hasDimensions &&
          (own
              ? tree.source?.ownerOfBlock(index)?.tag != 'img' &&
                    sid != block.styleId
              : true);

      if (block.kind == BlockKind.image &&
          tableEnd == null &&
          !endsWithCaption &&
          first &&
          last &&
          !imageContainer &&
          (own ||
              style.box.shadow?.isNotEmpty == true ||
              style.box.border != null)) {
        return;
      }
      final raw = local && own ? null : resolveBlockBox(style.box, context);
      final b = raw != null && rotate ? rotateBookBox(raw) : raw;
      // 横排装饰框的宽度随书页转成列高。只限制本块，外层连续背景仍铺满。
      if (rotate &&
          !local &&
          (block.kind != BlockKind.image || imageContainer) &&
          (own || style.size.hasDimensions)) {
        final sizes = style.size;
        final width = sizes.width,
            maxWidth = sizes.maxWidth,
            minWidth = sizes.minWidth;
        final autoWidth = own
            ? composer.measurer.autoTableTextWidth(block, style)
            : null;
        if (autoWidth != null) intrinsicLabel = true;
        if (autoWidth != null ||
            (width != null && !width.isAuto) ||
            (maxWidth != null && !maxWidth.isAuto) ||
            (minWidth != null && !minWidth.isAuto)) {
          final room = band.height - top - bottom;
          final extra = sizes.boxSizing == BoxSizingSpec.borderBox
              ? 0.0
              : (b?.insetTop ?? 0) + (b?.insetBottom ?? 0);
          var extent = autoWidth != null
              ? autoWidth + extra
              : width == null || width.isAuto
              ? room
              : px(width) + extra;
          if (maxWidth != null && !maxWidth.isAuto) {
            extent = math.min(extent, px(maxWidth) + extra);
          }
          extent = math.max(extent, px(sizes.minWidth) + extra);
          final free = math.max(0.0, room - extent);
          final before = margin?.left?.isAuto == true
              ? free * (margin?.right?.isAuto == true ? .5 : 1)
              : 0.0;
          top += before;
          bottom += free - before;
        }
      }
      if (rotate &&
          !local &&
          (block.kind != BlockKind.image || imageContainer) &&
          tableEnd == null) {
        final minSize = style.size.minHeight, height = style.size.height;
        if (minSize != null || height != null && !height.isAuto) {
          final space = context.copyWith(
            reference: math.max(1.0, band.width - leading - trailing),
          );
          double extent(Length? x) =>
              x == null || x.isAuto ? 0 : x.resolve(space);
          var requested = extent(height);
          if (style.size.maxHeight case final cap? when !cap.isAuto) {
            requested = math.min(requested, extent(cap));
          }
          final inner = style.size.boxSizing == BoxSizingSpec.borderBox
              ? 0.0
              : (b?.insetLeft ?? 0) + (b?.insetRight ?? 0);
          final required = math.min(
            band.width,
            math.max(extent(minSize), requested) + inner,
          );
          if (first && last) {
            requiredWidth = math.max(
              requiredWidth,
              required + leading + trailing,
            );
          }
          if (required > 0 && first && !last) _starts.add(id);
          if (last && !first && required > 0) _minimums[id] = required;
        }
      }
      if (b == null) return;
      if (b.background?.a != 0 && b.background != null ||
          b.backgroundImage != null ||
          b.shadows.isNotEmpty ||
          b.borderTop + b.borderRight + b.borderLeft + b.borderBottom > 0) {
        layers.add((
          id: id,
          box: b,
          first: first,
          last: last,
          top: top,
          bottom: bottom,
          leading: leading,
          trailing: trailing,
        ));
      }
      top += b.insetTop;
      bottom += b.insetBottom;
      if (first && b.insetRight > 0) {
        leading += b.insetRight;
        head = const VerticalMargin.zero();
        startOpen = false;
      }
      if (last && b.insetLeft > 0) {
        trailing += b.insetLeft;
        tail = const VerticalMargin.zero();
        endOpen = false;
      }
    }

    final chain = range == null
        ? tree.chains[index]
        : tree.chainOf(
            index,
            sourceOffset: range.$1,
            sourceEnd: range.$2,
            merged: [
              ...?tree.inlineEmpty[index],
              ...tree.emptyBefore(index + 1),
            ],
          );
    var nested = false;
    for (final c in chain) {
      if (tableEnd != null && (c.role == 'table' || c.tag == 'table')) break;
      if (c.elementId == stopAt) {
        add(c.elementId, c.styleId, c.first, c.last, own: true);
        break;
      }
      if (c.elementId == owner) {
        if (range == null) continue;
        nested = true;
      }
      // 只有已经整段随图画完的图注才能替父框收边。图注续页保留原来的末块。
      final end = tableEnd ?? captionEnd;
      final last = end == null || c.last
          ? c.last
          : tree.chains[end].any((e) => e.elementId == c.elementId && e.last);
      add(
        c.elementId,
        c.styleId,
        c.first,
        last,
        own: nested,
        endsWithCaption: captionEnd != null && !c.last && last,
      );
    }
    if (tableEnd == null && range == null && stopAt == null) {
      add(
        -1 - index,
        tree.authorStyleIdFor(index) ?? block.styleId,
        true,
        true,
        own: true,
      );
    }
    // 窄屏下限制所有层累计的留白，至少给正文留下一个完整的字格。
    final yScale = math.min(
      1.0,
      math.max(0.0, band.height - math.min(root, band.height)) /
          math.max(1.0, top + bottom),
    );
    final xScale = math.min(
      composer.titleSpaceScale,
      math.max(0.0, band.width - root * 2) / math.max(1.0, leading + trailing),
    );
    minWidth = requiredWidth.clamp(0.0, band.width);
    top *= yScale;
    bottom *= yScale;
    leading *= xScale;
    trailing *= xScale;
    _x = xScale;
    _y = yScale;
  }
  VerticalMargin beforeMargin = const VerticalMargin.zero(),
      afterMargin = const VerticalMargin.zero();
  double minWidth = 0;
  final _starts = <int>[];
  final _minimums = <int, double>{};
  double top = 0, bottom = 0, leading = 0, trailing = 0;
  double _x = 1, _y = 1;
  bool intrinsicLabel = false;
  bool bodySpacing = false;
  bool placed = false, continued = false;
  double right = 0;
  final layers = <_Layer>[];

  double begin(double edge) {
    right = edge;
    placed = false;
    return edge -
        (continued
            ? layers
                  .where((l) => l.box.cloneDecoration)
                  .fold(0.0, (n, l) => n + l.box.insetRight)
            : leading);
  }

  Rect content(Rect band) =>
      Rect.fromLTRB(0, band.top + top, band.right, band.bottom - bottom);
  double finish(
    Map<(int, int), VerticalFrame> frames,
    int band,
    Rect area,
    double edge, {
    required Map<int, double> starts,
    required bool more,
  }) {
    if (!placed) return right;
    var left = more ? 0.0 : math.max(0.0, edge - trailing);
    if (!more && !continued) {
      if (minWidth > 0) left = math.min(left, math.max(0.0, right - minWidth));
      // 无背景、无边框的容器不会产生绘图记录，仍须保留本栏起点。
      for (final id in _starts) {
        starts[id] = right;
      }
      for (final item in _minimums.entries) {
        final origin = starts.remove(item.key);
        final start = frames[(band, item.key)]?.rect.right ?? origin;
        if (start != null) {
          left = math.min(left, math.max(0.0, start - item.value - trailing));
        }
      }
    }
    for (final l in layers) {
      final key = (band, l.id);
      final old = frames[key];
      final last = !more && l.last;
      final first = !continued && l.first;
      final rect = Rect.fromLTRB(
        left + (last ? l.trailing * _x : 0),
        area.top + l.top * _y,
        old?.rect.right ?? (right - (first ? l.leading * _x : 0)),
        area.bottom - l.bottom * _y,
      );
      if (!rect.isEmpty) {
        frames[key] = (
          rect: rect,
          box: l.box,
          top: true,
          bottom: true,
          right: old?.right ?? (first || l.box.cloneDecoration),
          left: last || l.box.cloneDecoration,
        );
      }
    }
    continued = more;
    return left;
  }
}

/// 末段恰好结束也可能仍在同一个容器里。续页只延伸背景，不复制收尾边。
VerticalFrame continueVerticalFrame(VerticalFrame frame) {
  if (frame.left || frame.rect.left <= 0) return frame;
  final r = frame.rect;
  return (
    rect: Rect.fromLTRB(0, r.top, r.right, r.bottom),
    box: frame.box,
    top: frame.top,
    right: frame.right,
    bottom: frame.bottom,
    left: false,
  );
}

/// 背景按实际断列切片。同一行内样式下的相邻字共用一个圆角框。
Iterable<VerticalFrame> verticalInlineFrames(
  VerticalComposer composer,
  List<VerticalPiece> pieces,
  Map<(String, int, int), Rect> inlineBounds,
) sync* {
  int index = -1;
  String? blockId;
  final groups = <(int, int, double), VerticalFrame>{};
  for (final p in pieces) {
    if (p.rect.isEmpty || p.ink is HorizontalLineInk) continue;
    if (p.blockId != blockId) {
      blockId = p.blockId;
      index = composer.tree.blockIndexById[blockId] ?? -1;
    }
    if (index < 0) continue;
    final block = composer.content.blocks[index];
    for (final span in block.inlineBoxes) {
      if (span.start >= p.end || span.end <= p.start) continue;
      final bounds = inlineBounds.isEmpty
          ? null
          : inlineBounds[(p.blockId, span.start, span.end)];
      // 先合并同一独立框的文字，不能只按每个字的墨迹画一条窄底色。
      final key = (index, span.id, (bounds ?? p.rect).center.dx);
      if (bounds != null && groups.containsKey(key)) continue;
      var earlier = groups[key];
      if (earlier != null && p.rect.top + 0.01 < earlier.rect.bottom) {
        yield earlier;
        earlier = null;
      }
      final corner = composer.tree.frameLabels.contains(index);
      final box = earlier?.box ?? composer.inlineBox(span);
      if (box == null) continue;
      final rect = bounds ?? p.rect;
      final frame = Rect.fromLTRB(
        rect.left - (corner ? 0 : box.insetLeft),
        earlier?.rect.top ?? rect.top,
        rect.right + (corner ? 0 : box.insetRight),
        rect.bottom,
      );
      groups[key] = (
        rect: frame,
        box: box,
        top: earlier?.top ?? (p.start <= span.start && span.first),
        bottom: (bounds != null || p.end >= span.end) && span.last,
        right: true,
        left: true,
      );
    }
  }
  yield* groups.values;
}
