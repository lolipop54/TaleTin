import 'dart:math' as math;
import 'dart:ui';

import '../measured_block.dart' show BlockBox;

import 'package:flutter/painting.dart' show TextPainter, TextSpan, TextStyle;

/// Positions in the page's content box and offsets in the unchanged text block.
typedef VerticalPiece = ({
  String blockId,
  int start,
  int end,
  Rect rect,
  // 本字前方因两端对齐增加的间距，供命中和高亮使用，不包括图片或栏间留白。
  double gapBefore,
  VerticalInk ink,
});

typedef VerticalTableCellBox = ({
  int row,
  int column,
  bool header,
  Rect rect,
  Color? background,
  bool styled,
});

/// 预览与查看窗口使用同一套原文和绘图坐标，仅改变显示比例。
typedef VerticalTableView = ({Rect preview, double scale});

class VerticalScaledInk extends VerticalInk {
  const VerticalScaledInk(this.inner, this.scale);
  final VerticalInk inner;
  final double scale;
  @override
  Color? get foreground => inner.foreground;
  @override
  bool get link => inner.link;
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    canvas.save();
    canvas.translate(cell.left, cell.top);
    canvas.scale(scale);
    inner.paint(canvas, Offset.zero & (cell.size / scale), brush);
    canvas.restore();
  }
}

/// 同一个容器可以跨页。只给真实的起止边绘制描边和圆角。
typedef VerticalFrame = ({
  Rect rect,
  BlockBox box,
  bool top,
  bool right,
  bool bottom,
  bool left,
});

// 同一容器的切片共享底图宽度，保留各自的起点。
class VerticalBackgroundSpan {
  double width = 0;
}

typedef VerticalBackgroundSlice = ({
  VerticalBackgroundSpan span,
  double before,
});

class VerticalPage {
  const VerticalPage(
    this.pieces, {
    this.frames = const [],
    this.legendGaps = const {},
    this.cells = const [],
    this.tableView,
    this.rules = const [],
    this.repeated = const [],
    this.imageLeft,
    this.advance,
    this.backgrounds = const {},
  });

  /// 排版器给出的下列起点，包含作者留白、段距和列距。
  final double? advance;
  final Map<int, Rect> legendGaps;
  final Map<int, VerticalBackgroundSlice> backgrounds;
  Rect? backgroundArea(int index) {
    final item = backgrounds[index];
    if (item == null) return null;
    final r = frames[index].rect;
    final right = r.right + item.before;
    return Rect.fromLTRB(right - item.span.width, r.top, right, r.bottom);
  }

  // 分页的页尾空白不属于连续画布。保留真实外框和多栏分隔线，
  // 以及正常列距。只有图片的独立画页保留作者的整页面积。
  double scrollExtent(double width, double em) {
    if (pieces.isEmpty && imageLeft == null || tableView != null) return width;
    var left = imageLeft ?? width;
    for (final piece in pieces) {
      if (piece.rect.left < left) left = piece.rect.left;
    }
    for (final item in repeated) {
      if (item.rect.left < left) left = item.rect.left;
    }
    for (final frame in frames) {
      if (frame.left && frame.rect.left < left) left = frame.rect.left;
    }
    for (final cell in cells) {
      if (cell.rect.left < left) left = cell.rect.left;
    }
    for (final rule in rules) {
      if (rule.left < left) left = rule.left;
    }
    return math.max(width - left, advance ?? width - left).clamp(1.0, width);
  }

  final double? imageLeft;
  final List<VerticalPiece> pieces;
  final List<VerticalFrame> frames;
  final List<VerticalTableCellBox> cells;
  final VerticalTableView? tableView;
  final List<Rect> rules;
  final List<VerticalPiece> repeated;

  VerticalPiece? pieceAt(Offset point) =>
      pieces.where((piece) => piece.rect.contains(point)).firstOrNull;

  void paintBackground(Canvas canvas, Color textColor, Color paper) {
    final border = Color.alphaBlend(textColor.withValues(alpha: .32), paper);
    for (final cell in cells) {
      if (cell.styled) continue;
      final background = cell.background;
      if (background != null && paper.computeLuminance() >= .35) {
        canvas.drawRect(cell.rect, Paint()..color = background);
      } else if (background != null || cell.header) {
        canvas.drawRect(
          cell.rect,
          Paint()..color = textColor.withValues(alpha: .07),
        );
      }
    }
    // 描边在高亮之前绘制，共用合并格的真实轮廓。
    final line = Paint()
      ..color = border
      ..style = PaintingStyle.stroke
      ..strokeWidth = .65;
    for (final cell in cells) {
      if (!cell.styled) canvas.drawRect(cell.rect, line);
    }
    for (final rule in rules) {
      canvas.drawRect(rule, Paint()..color = border);
    }
  }

  void paint(
    Canvas canvas,
    Color color, {
    Color? linkColor,
    Color Function(Color, Rect)? adapt,
  }) {
    final brush = Paint();
    void draw(VerticalPiece piece) {
      if (piece.rect.isEmpty) return;
      final ink = piece.ink;
      final author = ink.foreground ?? (ink.link ? linkColor : null);
      brush.color = author == null
          ? color
          : adapt?.call(author, piece.rect) ?? author;
      ink.paintAdapted(canvas, piece.rect, brush, adapt);
    }

    pieces.forEach(draw);
    repeated.forEach(draw);
  }
}

abstract class VerticalInk {
  const VerticalInk();
  double get sideSpace => 0;
  Color? get foreground => null;
  bool get link => false;
  double get em => 0;
  void paint(Canvas canvas, Rect cell, Paint brush);
  void paintAdapted(
    Canvas canvas,
    Rect cell,
    Paint brush,
    Color Function(Color, Rect)? adapt,
  ) => paint(canvas, cell, brush);
}

class VerticalOutlineInk extends VerticalInk {
  const VerticalOutlineInk(this.paths, this.scale);
  final List<({Path outline, double x, double y})> paths;
  final double scale;

  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    canvas.save();
    canvas.translate(cell.center.dx, cell.top);
    canvas.scale(scale, -scale);
    for (final glyph in paths) {
      canvas.save();
      canvas.translate(glyph.x, glyph.y);
      canvas.drawPath(glyph.outline, brush);
      canvas.restore();
    }
    canvas.restore();
  }
}

class VerticalTextInk extends VerticalInk {
  const VerticalTextInk(this.text, this.style, {this.sideways = false});
  final String text;
  final TextStyle style;
  final bool sideways;

  TextPainter painter(Color color) => TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(color: color),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  double get width {
    final layout = painter(const Color(0xff000000));
    final width = layout.width;
    layout.dispose();
    return width;
  }

  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    final text = painter(brush.color);
    canvas.save();
    canvas.translate(cell.center.dx, cell.center.dy);
    if (sideways) canvas.rotate(1.5707963267948966);
    final cap = sideways ? cell.height : cell.width;
    if (text.width > cap) canvas.scale(cap / text.width, 1);
    text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
    canvas.restore();
    text.dispose();
  }
}
