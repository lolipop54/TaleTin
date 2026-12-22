import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../../../domain/models/reader_page_margins.dart';
import '../../../core/theme/reading_background_texture.dart';
export '../../../core/theme/reading_background_texture.dart'
    show paintReadingBackground, ReadingBackgroundPainter;

import 'package:flutter/material.dart';

/// 纸边尺寸同时供正文留白、书签和动画裁剪使用，避免各层独立估算。
const double bookEdgeWidth = 12;
const double bookSpineWidth = 14;

double spreadTextWidth(double width, ReaderPageMargins margins, bool edges) =>
    math.max(
      1,
      width / 2 -
          margins.left -
          margins.right -
          (edges ? 2 * bookSpineWidth : 0),
    );

/// 书边页叠：6 层，每层 2dp；越靠外越向里缩，形成一眼能看出的阶梯。
const int bookEdgeLayers = 6;
const double bookEdgeLayerWidth = bookEdgeWidth / bookEdgeLayers;
const double bookEdgeLayerInset = 1.2;
const double bookEdgeSeamWidth = .8;
const double bookEdgeHighlightWidth = .35;

/// 顶层纸面和覆盖翻页使用同一条边线。左右外侧的页叠独立绘制。
Rect readingPaperBounds(
  Size size, {
  required bool edges,
  bool spread = false,
}) => Rect.fromLTRB(
  edges && spread ? bookEdgeWidth : 0,
  0,
  size.width - (edges ? bookEdgeWidth : 0),
  size.height,
);

Rect spreadLeafBounds(Size half, int side, {required bool edges}) =>
    side == 0 && edges
    ? Rect.fromLTRB(bookEdgeWidth, 0, half.width, half.height)
    : readingPaperBounds(half, edges: edges);

// 满版插画按纸面居中，抵消镜像边距给普通正文带来的横移。
double spreadArtworkShift(
  Size half,
  int side, {
  required bool edges,
  required ReaderPageMargins margins,
}) =>
    spreadLeafBounds(half, side, edges: edges).center.dx -
    half.width / 2 -
    margins.forSpreadSide(side).horizontalOffset;

Color _bookEdgeFace(Color paper, int layer) =>
    Color.lerp(paper, Colors.black, .025 + layer * .04)!;

Color _bookEdgeTint(int layer) =>
    Colors.black.withValues(alpha: .025 + layer * .016);

final _edgeCuts = <bool, ({Size size, Path path})>{};

Path _edgeCut(Size size, bool left, double boundary) {
  final old = _edgeCuts[left];
  if (old?.size == size) return old!.path;
  final path = Path();
  for (var i = 0; i < bookEdgeLayers; i++) {
    final x = left
        ? boundary - (i + 1) * bookEdgeLayerWidth
        : boundary + i * bookEdgeLayerWidth;
    final y = i * bookEdgeLayerInset;
    path.addRect(Rect.fromLTRB(x, y, x + bookEdgeLayerWidth, size.height - y));
  }
  _edgeCuts[left] = (size: size, path: path);
  return path;
}

/// 同纸面坐标，只提交所需的 12dp 源图；滚动时也无需再提交整张底图。
void paintReadingEdge(
  Canvas canvas,
  Rect paper,
  bool left,
  Color base,
  ui.Image? image,
) {
  final width = math.min(bookEdgeWidth, paper.width);
  final strip = Rect.fromLTWH(
    left ? paper.left : paper.right - width,
    paper.top,
    width,
    paper.height,
  );
  canvas.drawRect(strip, Paint()..color = base);
  if (image == null || strip.isEmpty) return;
  final pixels = width * image.width / paper.width;
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(
      left ? 0 : image.width - pixels,
      0,
      pixels,
      image.height.toDouble(),
    ),
    strip,
    Paint()..filterQuality = FilterQuality.low,
  );
}

/// WebView平移页的装饰随该页移动；颜色来自当前主题，没有固定浅色贴图。
String bookPaperSvg(Color paper, {bool hasBackgroundImage = false}) {
  String hex(Color c) => '#${c.toARGB32().toRadixString(16).substring(2)}';
  final base = hex(paper), dark = hex(Color.lerp(paper, Colors.black, .4)!);
  final light = hex(Color.lerp(paper, Colors.white, .22)!);
  String edge(int layer) {
    final x = -bookEdgeWidth + layer * bookEdgeLayerWidth;
    final y = layer * bookEdgeLayerInset;
    // 有背景图时页叠只叠一层很轻的明暗，让图片能透出来；没有背景图时
    // 用不透明纸色，和 Flutter 的页叠保持同一套明暗。
    final face = hasBackgroundImage
        ? '<rect x="$x" y="$y" width="$bookEdgeLayerWidth" height="100%" '
              'fill="${layer.isEven ? '#FFFFFF' : '#000000'}" fill-opacity=".055"/>'
        : '<rect x="$x" y="$y" width="$bookEdgeLayerWidth" height="100%" '
              'fill="${hex(_bookEdgeFace(paper, layer))}"/>';
    return '$face'
        '<path d="M$x $y V100000" stroke="#000000" stroke-opacity=".44" '
        'stroke-width="$bookEdgeSeamWidth"/>'
        '<path d="M${x + bookEdgeSeamWidth} $y V100000" stroke="#FFFFFF" '
        'stroke-opacity=".30" stroke-width="$bookEdgeHighlightWidth"/>';
  }

  return '<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%">'
      '<defs><linearGradient id="spine"><stop stop-color="$dark"/>'
      '<stop offset=".65" stop-color="$light" stop-opacity=".2"/>'
      '<stop offset="1" stop-color="$base" stop-opacity="0"/></linearGradient></defs>'
      '<path d="M8 0 Q0 0 0 8 V100000 H14 V0 Z" fill="url(#spine)"/>'
      '<svg x="100%" width="$bookEdgeWidth" height="100%" style="overflow:visible">'
      '${[for (var i = bookEdgeLayers - 1; i >= 0; i--) edge(i)].join()}'
      '</svg></svg>';
}

void paintBookPaper(
  Canvas canvas,
  Size size,
  Color paper, {
  bool edges = true,
  bool spread = false,
  ui.Image? backgroundImage,
  bool preserveBackground = false,
  bool paintPaper = true,
  void Function(Canvas canvas, bool left)? edgePaper,
}) {
  if (size.isEmpty) return;
  final dark = Color.lerp(paper, Colors.black, .58)!;
  final light = Color.lerp(paper, Colors.white, .22)!;
  // 简化排版的背景独立画在纸面内，页叠的暗缝仅补在外侧。
  // 原书兼容画法依旧允许背景图透过页叠。
  if (!paintPaper) {
    final bounds = readingPaperBounds(size, edges: edges, spread: spread);
    final gap = Paint()..color = dark;
    if (bounds.left > 0) {
      canvas.drawRect(Rect.fromLTRB(0, 0, bounds.left, size.height), gap);
    }
    if (bounds.right < size.width) {
      canvas.drawRect(
        Rect.fromLTRB(bounds.right, 0, size.width, size.height),
        gap,
      );
    }
  } else if (!preserveBackground && backgroundImage != null && edges) {
    final path = Path()
      ..addRect(
        Rect.fromLTWH(
          size.width - bookEdgeWidth,
          0,
          bookEdgeWidth,
          size.height,
        ),
      );
    if (spread) {
      path.addRect(Rect.fromLTWH(0, 0, bookEdgeWidth, size.height));
    }
    canvas.save();
    canvas.clipPath(path);
    paintReadingBackground(canvas, size, paper, backgroundImage);
    canvas.restore();
  } else if (!preserveBackground && backgroundImage == null) {
    canvas.drawRect(Offset.zero & size, Paint()..color = dark);
  }
  void stack(bool left) {
    canvas.save();
    if (edgePaper != null) {
      // 一侧六层合成一个裁切范围，只重放一次纸面背景。镜像把最靠边的
      // 纹理接到第一层，后续各层依次取稍向内的窄条，不复制整页或正文。
      final boundary = left ? bookEdgeWidth : size.width - bookEdgeWidth;
      canvas.save();
      canvas.clipPath(_edgeCut(size, left, boundary), doAntiAlias: false);
      canvas.translate(2 * boundary, 0);
      canvas.scale(-1, 1);
      edgePaper(canvas, left);
      canvas.restore();
    }
    if (left) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    // 从最外层画到最内层；每层向内缩一点，形成阶梯状页叠。
    for (var i = bookEdgeLayers - 1; i >= 0; i--) {
      final x = size.width - bookEdgeWidth + i * bookEdgeLayerWidth;
      final inset = i * bookEdgeLayerInset;
      final rect = Rect.fromLTRB(
        x,
        inset,
        x + bookEdgeLayerWidth,
        size.height - inset,
      );
      canvas.save();
      canvas.clipRect(rect);
      if (edgePaper != null) {
        canvas.drawRect(rect, Paint()..color = _bookEdgeTint(i));
      } else if (!paintPaper) {
        canvas.drawRect(rect, Paint()..color = _bookEdgeFace(paper, i));
      } else if (preserveBackground) {
        canvas.drawRect(rect, Paint()..color = _bookEdgeTint(i));
      } else if (backgroundImage == null) {
        canvas.drawRect(rect, Paint()..color = _bookEdgeFace(paper, i));
      } else {
        // 每层是一张独立的纸：先取自己在整页背景图里的那一条，再压一层
        // 很轻的阴影。取图片而不是铺半透明纸色，背景图不会被洗白。
        final visualLeft = left ? size.width - rect.right : rect.left;
        canvas.drawImageRect(
          backgroundImage,
          Rect.fromLTWH(
            backgroundImage.width * visualLeft / size.width,
            backgroundImage.height * rect.top / size.height,
            backgroundImage.width * rect.width / size.width,
            backgroundImage.height * rect.height / size.height,
          ),
          rect,
          Paint()..filterQuality = FilterQuality.low,
        );
        canvas.drawRect(rect, Paint()..color = _bookEdgeTint(i));
      }
      // 页与页之间的暗缝和紧挨着的纸白高光，远看也能分出层。
      canvas.drawLine(
        Offset(x, inset),
        Offset(x, size.height - inset),
        Paint()
          ..color = Colors.black.withValues(alpha: .44)
          ..strokeWidth = bookEdgeSeamWidth,
      );
      canvas.drawLine(
        Offset(x + bookEdgeSeamWidth, inset),
        Offset(x + bookEdgeSeamWidth, size.height - inset),
        Paint()
          ..color = Colors.white.withValues(alpha: .30)
          ..strokeWidth = bookEdgeHighlightWidth,
      );
      canvas.restore();
    }
    canvas.restore();
  }

  if (edges) {
    stack(false);
    if (spread) stack(true);
  }
  final bounds = readingPaperBounds(size, edges: edges, spread: spread);
  final left = bounds.left;
  final right = bounds.right;
  final mid = size.width / 2;
  // 曲线仅作用在装订处，正文纸面的外角保持平直。
  Path leaf(double l, double r, bool spineRight) {
    const bend = 8.0;
    return spineRight
        ? (Path()
            ..moveTo(l, 0)
            ..lineTo(r - bend, 0)
            ..quadraticBezierTo(r, 0, r, bend)
            ..lineTo(r, size.height - bend)
            ..quadraticBezierTo(r, size.height, r - bend, size.height)
            ..lineTo(l, size.height)
            ..close())
        : (Path()
            ..moveTo(l + bend, 0)
            ..lineTo(r, 0)
            ..lineTo(r, size.height)
            ..lineTo(l + bend, size.height)
            ..quadraticBezierTo(l, size.height, l, size.height - bend)
            ..lineTo(l, bend)
            ..quadraticBezierTo(l, 0, l + bend, 0)
            ..close());
  }

  void sheet(double l, double r, bool spineRight) {
    final path = leaf(l, r, spineRight);
    if (paintPaper && !preserveBackground) {
      canvas.drawPath(path, Paint()..color = paper);
    }
    final w = math.min(bookSpineWidth, (r - l) / 6);
    final rect = Rect.fromLTWH(spineRight ? r - w : l, 0, w, size.height);
    canvas.save();
    canvas.clipPath(path);
    if (paintPaper && !preserveBackground && backgroundImage != null) {
      paintReadingBackground(canvas, size, paper, backgroundImage);
    }
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: spineRight
              ? [paper.withValues(alpha: 0), dark.withValues(alpha: .5)]
              : [
                  dark.withValues(alpha: .5),
                  light.withValues(alpha: .15),
                  paper.withValues(alpha: 0),
                ],
          stops: spineRight ? null : const [0, .65, 1],
        ).createShader(rect),
    );
    canvas.restore();
  }

  if (spread) {
    sheet(left, mid, true);
    sheet(mid, right, false);
  } else {
    sheet(left, right, false);
  }
}

class BookPaperPainter extends CustomPainter {
  const BookPaperPainter(
    this.paper, {
    this.edges = true,
    this.spread = false,
    this.decorationOnly = false,
    this.backgroundImage,
    this.preserveBackground = false,
    this.paintPaper = true,
  });
  final Color paper;
  final ui.Image? backgroundImage;
  final bool edges, spread, decorationOnly;
  final bool preserveBackground;
  final bool paintPaper;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (decorationOnly) {
      final path = Path()
        ..addRect(
          Rect.fromLTWH(
            0,
            0,
            spread ? bookEdgeWidth : bookSpineWidth,
            size.height,
          ),
        )
        ..addRect(
          Rect.fromLTWH(
            size.width - bookEdgeWidth,
            0,
            bookEdgeWidth,
            size.height,
          ),
        );
      if (spread) {
        path.addRect(
          Rect.fromLTWH(
            size.width / 2 - bookSpineWidth,
            0,
            bookSpineWidth * 2,
            size.height,
          ),
        );
      }
      canvas.clipPath(path);
    }
    paintBookPaper(
      canvas,
      size,
      paper,
      edges: edges,
      spread: spread,
      backgroundImage: backgroundImage,
      preserveBackground: preserveBackground,
      paintPaper: paintPaper,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(BookPaperPainter old) =>
      old.paintPaper != paintPaper ||
      old.paper != paper ||
      old.backgroundImage != backgroundImage ||
      old.preserveBackground != preserveBackground ||
      old.edges != edges ||
      old.spread != spread ||
      old.decorationOnly != decorationOnly;
}
