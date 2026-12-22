import 'dart:math' as math;
import 'dart:ui';

import '../styles/computed_style.dart';
import '../styles/style_value.dart';

/// 一章只有一张图时，过大的固定画布和上下留白在小纸面上会挤掉图片。
/// 仅分页模式的调用方使用。小图、百分比、图文混排沿用书内尺寸。
bool oversizedImagePage(ComputedStyle? style, Size viewport) {
  final width = style?.size.width, height = style?.size.height;
  if (width is! PxLength ||
      height is! PxLength ||
      width.value <= 0 ||
      height.value <= 0) {
    return false;
  }
  final margin = style?.block.margin;
  double space(Length? v) => v is PxLength ? math.max(0.0, v.value) : 0.0;
  return width.value > viewport.width &&
      height.value + space(margin?.top) + space(margin?.bottom) >
          viewport.height;
}

Size containPageImage(Size natural, Size viewport) =>
    natural *
    math.min(viewport.width / natural.width, viewport.height / natural.height);

/// 保留原图尺寸，绘制时用当前元素内容框计算图片的位置。书内一张图可以有多个不同的 fit。
class BookImageFit {
  const BookImageFit._(this.mode, this.intrinsic);
  // 装饰图保留原始解码方向。布局和点击使用转后的矩形。
  const BookImageFit.divider(this.intrinsic) : mode = 'vertical-divider';
  bool get quarterTurn => mode == 'vertical-divider';
  final String mode;
  final Size intrinsic;

  static BookImageFit? of(String? mode, num? width, num? height) {
    if (mode == null ||
        mode == 'fill' ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return null;
    }
    return BookImageFit._(mode, Size(width.toDouble(), height.toDouble()));
  }

  Rect destination(Rect box) {
    final sx = box.width / intrinsic.width, sy = box.height / intrinsic.height;
    final scale = switch (mode) {
      'cover' => math.max(sx, sy),
      'contain' => math.min(sx, sy),
      'scale-down' => math.min(1.0, math.min(sx, sy)),
      'none' => 1.0,
      _ => null,
    };
    return scale == null
        ? box
        : Rect.fromCenter(
            center: box.center,
            width: intrinsic.width * scale,
            height: intrinsic.height * scale,
          );
  }

  List<Object> toJson() => [mode, intrinsic.width, intrinsic.height];

  static BookImageFit? fromJson(Object? raw) => raw is List && raw.length == 3
      ? of(raw[0] as String, raw[1] as num, raw[2] as num)
      : null;
}
