import 'dart:ui' show Size;

import 'display_tree.dart';
import 'measured_block.dart';
import '../../domain/models/book_document.dart';

/// 分页按当前栏的正常显示尺寸计算，最多等比缩小 40%。
const minimumCompactImageScale = .6;

/// 只在本次分页中保留当前一组首图最终落纸的尺寸。翻页不丢，换版心重算。
/// 外框限宽或高度不同导致正常图框不同时，让各图仍按自己的约束排版。
class GalleryImageSizing {
  String? _leader;
  Size? _normal;
  Size? _placed;

  void start(String id, Size normal, Size placed) {
    _leader = id;
    _normal = normal;
    _placed = placed;
  }

  Size? target(String leader, Size normal) {
    if (_leader != leader ||
        (_normal!.width - normal.width).abs() > .001 ||
        (_normal!.height - normal.height).abs() > .001) {
      return null;
    }
    return _placed;
  }
}

/// 两个方向都按可用长度的比例取较小值。null 表示应换页，不能强行缩到下限。
double? compactImageScale(
  double widthRatio,
  double heightRatio, {
  double tolerance = 1e-9,
}) {
  final fit = widthRatio < heightRatio ? widthRatio : heightRatio;
  if (fit + tolerance < minimumCompactImageScale) return null;
  return fit.clamp(minimumCompactImageScale, 1.0);
}

final _detailImageLabel = RegExp(
  r'地图|地圖|示意[图圖]|流程[图圖]|结构图|結構圖|线路图|線路圖|电路图|電路圖|'
  r'\b(?:map|diagram|schematic|flowchart)\b',
  caseSensitive: false,
);

bool canCompactIllustration(MeasuredBlock image, DisplayTree? tree) {
  if (image.kind != BlockKind.image ||
      image.imageSize == null ||
      image.isDecoration ||
      image.paperArtwork ||
      image.pageTop != null ||
      image.imageFit?.mode == 'none' ||
      tree?.fullPageImageId == image.blockId ||
      tree?.openingArtworkEdges.containsKey(image.blockId) == true ||
      tree?.portraits.containsKey(image.blockId) == true ||
      _detailImageLabel.hasMatch(image.alt ?? '')) {
    return false;
  }
  final caption = tree?.galleryCaptions[image.blockId];
  return caption == null ||
      !caption.runs.any((run) => _detailImageLabel.hasMatch(run.text));
}
