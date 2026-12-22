part of 'vertical_paginator.dart';

/// 图注和侧表题都与主体成组，不再经过正文的 _begin / _finish。
/// 文字、空白和边框必须用同一组尺寸计算，避免挤掉最后一列。
class _CaptionBox {
  _CaptionBox(
    VerticalComposer composer,
    int index,
    double em,
    double extent,
    bool native,
  ) {
    final b = composer.content.blocks[index];
    final style = composer
        .styles?[composer.tree.authorStyleIdFor(index) ?? b.styleId ?? 0];
    if (style == null) return;
    final ctx = LengthContext(
      fontSize: em,
      rootFontSize: composer.fontSize,
      reference: extent,
    );
    final raw = resolveBlockBox(style.box, ctx);
    box = raw == null || native ? raw : rotateBookBox(raw);
    final m = style.block.margin;
    double px(Length? l) =>
        l == null || l.isAuto ? 0 : math.max(0, l.resolve(ctx));
    margin = native
        ? EdgeInsets.fromLTRB(
            px(m?.left),
            px(m?.top),
            px(m?.right),
            px(m?.bottom),
          )
        : EdgeInsets.fromLTRB(
            px(m?.bottom),
            px(m?.left),
            px(m?.top),
            px(m?.right),
          );
    final f = box;
    if (f != null) {
      padding = EdgeInsets.fromLTRB(
        f.insetLeft,
        f.insetTop,
        f.insetRight,
        f.insetBottom,
      );
    }
    final align = style.block.textAlign?.name;
    fraction = switch (align) {
      'left' || 'start' => 0,
      'right' || 'end' => 1,
      _ => .5,
    };
    final axes = BoxSizeResolver(
      ctx,
      style.size,
      raw,
      parentHeight: native ? extent : composer.options.contentWidth,
    );
    final along = native ? axes.height : axes.width;
    final across = native ? axes.width : axes.height;
    length = along;
    limit = along.definite ?? (along.maximum == null ? null : along.upper);
    minimum = math.min(composer.options.contentWidth, across.use(0));
    final start = native ? m?.top : m?.left,
        end = native ? m?.bottom : m?.right;
    if (start?.isAuto == true) offsetFraction = end?.isAuto == true ? .5 : 1;
  }
  BlockBox? box;
  double fraction = .5;
  double? limit;
  BoxAxisSize length = const BoxAxisSize(null, null, null);
  double minimum = 0, offsetFraction = 0;
  double offset(double height) =>
      math.max(0, height - room(height) - edges.vertical) * offsetFraction;
  double extraSpace(double columns) => math.max(0, minimum - columns);
  EdgeInsets margin = EdgeInsets.zero, padding = EdgeInsets.zero;
  EdgeInsets get edges => margin + padding;
  double room(double height) =>
      math.max(1, math.min(limit ?? height, height - edges.vertical));
  void paint(List<VerticalFrame> frames, Rect outer, {bool continued = false}) {
    final b = box;
    if (b == null) return;
    final r = margin.deflateRect(outer);
    if (!r.isEmpty) {
      frames.add((
        rect: r,
        box: b,
        top: true,
        right: true,
        bottom: true,
        left: !continued || b.cloneDecoration,
      ));
    }
  }
}
