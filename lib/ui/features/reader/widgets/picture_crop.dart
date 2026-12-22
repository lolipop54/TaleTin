import 'package:flutter/painting.dart';

import '../../../../domain/models/locator.dart';

/// 原图和降采样图共用一条分界。奇数宽时中间那列归右半，不随阅读方向变。
class PictureCrop {
  const PictureCrop(this.width, this.side);
  final int width;
  final ImageSide? side;

  int get start => side == ImageSide.right ? width ~/ 2 : 0;
  int get columns => switch (side) {
    ImageSide.left => width ~/ 2,
    ImageSide.right => width - start,
    null => width,
  };

  // 取较窄一侧决定两半共用的解码尺寸。宽度不变会让半页只有所需清晰度的一半。
  double get decodeFactor => side == null ? 1 : width / (width ~/ 2);

  Rect source(Size decoded) {
    final seam = decoded.width * (width ~/ 2) / width;
    return Rect.fromLTRB(
      side == ImageSide.right ? seam : 0,
      0,
      side == ImageSide.left ? seam : decoded.width,
      decoded.height,
    );
  }

  /// 先裁原图，再适配纸面。普通绘制、放大和点图命中都使用相同的目标范围。
  ({Rect src, Rect dst}) fit(Size decoded, Rect slot, BoxFit mode) {
    final part = source(decoded);
    final sizes = applyBoxFit(mode, part.size, slot.size);
    return (
      src: Alignment.center.inscribe(sizes.source, part),
      dst: Alignment.center.inscribe(sizes.destination, slot),
    );
  }
}
