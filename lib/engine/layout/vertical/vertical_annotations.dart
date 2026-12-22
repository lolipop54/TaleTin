import 'dart:ui' as ui;

import '../../styles/style_box_value.dart' show TextDecorationLineStyle;

import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'vertical_page.dart';
import '../layout_options.dart';
import 'vertical_typesetting.dart';

class VerticalScriptInk extends VerticalInk {
  const VerticalScriptInk(this.inner, this.upper);
  final VerticalInk inner;
  @override
  Color? get foreground => inner.foreground;
  @override
  bool get link => inner.link;
  @override
  double get em => inner.em;
  final bool upper;
  @override
  double get sideSpace => upper ? kSuperscriptShift : kSubscriptShift;
  double get scriptScale => kScriptScale;
  Rect bounds(Rect cell) => Rect.fromCenter(
    center: cell.center.translate(
      (upper ? kSuperscriptShift : -kSubscriptShift) * cell.width,
      0,
    ),
    width: cell.width * scriptScale,
    height: cell.height,
  );
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    canvas.save();
    canvas.translate(bounds(cell).center.dx, cell.top);
    canvas.scale(kScriptScale);
    inner.paint(
      canvas,
      Rect.fromLTWH(-cell.width / 2, 0, cell.width, cell.height / kScriptScale),
      brush,
    );
    canvas.restore();
  }
}

class VerticalDecoratedInk extends VerticalInk {
  const VerticalDecoratedInk(
    this.inner,
    this.mark,
    this.line,
    this.left,
    this.color, {
    this.overline = false,
    this.pattern,
    this.stroke,
    this.lineColor,
  });
  final bool overline;
  final TextDecorationLineStyle? pattern;
  final double? stroke;
  final Color? lineColor;
  final VerticalInk inner;
  @override
  Color? get foreground => inner.foreground;
  @override
  bool get link => inner.link;
  @override
  double get em => inner.em;
  final String? mark;
  final bool line, left;
  final Color? color;

  @override
  double get sideSpace => inner.sideSpace + (mark != null ? .42 : .18);

  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    inner.paint(canvas, cell, brush);
    final inkColor = color ?? brush.color;
    final offset = cell.width * (mark != null ? .16 : .08);
    final side = inner.sideSpace * cell.width;
    final x = left ? cell.left - offset - side : cell.right + offset + side;
    if (line || overline) {
      final pen = Paint()
        ..color = lineColor ?? brush.color
        ..strokeWidth = math.max(.5, stroke ?? cell.width * .035)
        ..style = PaintingStyle.stroke;
      if (line) _rule(canvas, cell, cell.left - offset - side, pen);
      if (overline) _rule(canvas, cell, cell.right + offset + side, pen);
    }
    if (mark case final value?) {
      final size = cell.width * .36;
      VerticalTextInk(value, TextStyle(fontSize: size)).paint(
        canvas,
        Rect.fromCenter(
          center: Offset(x, cell.center.dy),
          width: size,
          height: size,
        ),
        Paint()..color = inkColor,
      );
    }
  }

  void _rule(Canvas canvas, Rect cell, double x, Paint pen) {
    final w = pen.strokeWidth;
    final y = cell.top, end = cell.bottom;
    if (pattern == TextDecorationLineStyle.wavy) {
      final path = Path()..moveTo(x, y);
      final count = math.max(1, (cell.height / (w * 6)).round());
      final dy = cell.height / count;
      for (var i = 0; i < count; i++) {
        path.relativeCubicTo(3 * w, dy / 3, -3 * w, dy * 2 / 3, 0, dy);
      }
      canvas.drawPath(path, pen);
    } else if (pattern == TextDecorationLineStyle.dashed ||
        pattern == TextDecorationLineStyle.dotted) {
      final dotted = pattern == TextDecorationLineStyle.dotted;
      pen.strokeCap = dotted ? StrokeCap.round : StrokeCap.butt;
      final step = dotted ? w * 3 : w * 6;
      for (double at = y; at < end; at += step) {
        canvas.drawLine(
          Offset(x, at),
          Offset(x, math.min(at + (dotted ? .01 : w * 4), end)),
          pen,
        );
      }
    } else {
      canvas.drawLine(Offset(x, y), Offset(x, end), pen);
      if (pattern == TextDecorationLineStyle.double) {
        final other = x + (x < cell.center.dx ? -2 : 2) * w;
        canvas.drawLine(Offset(other, y), Offset(other, end), pen);
      }
    }
  }
}

/// 先按较长的一侧占用行进距离。把母字和注音当作不可拆的一个排版单位。
class VerticalRubyInk extends VerticalInk {
  const VerticalRubyInk(this.base, this.label, this.left, [this._ratio = .46]);
  final List<VerticalUnit> base, label;
  final bool left;

  @override
  double get sideSpace => _ratio + _gap;
  // 同字号下，20px 母字与 9.2px 注音中心相隔 15px（浏览器测量）。
  final double _ratio;
  static const _gap = .02;

  Rect labelBox(Rect cell) {
    final labelWidth = cell.width * _ratio;
    final x = left
        ? cell.left - labelWidth - cell.width * _gap
        : cell.right + cell.width * _gap;
    return Rect.fromLTWH(x, cell.top, labelWidth, cell.height);
  }

  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    paintAdapted(canvas, cell, brush, null);
  }

  @override
  void paintAdapted(
    Canvas canvas,
    Rect cell,
    Paint brush,
    Color Function(Color, Rect)? adapt,
  ) {
    _series(canvas, brush, cell, base, adapt);
    _series(canvas, brush, labelBox(cell), label, adapt);
  }

  void _series(
    Canvas canvas,
    Paint brush,
    Rect box,
    List<VerticalUnit> units,
    Color Function(Color, Rect)? adapt,
  ) {
    final advance = units.fold(0.0, (n, u) => n + u.advance);
    if (advance <= 0 || box.isEmpty) return;
    final scale = math.min(1.0, box.height / advance);
    canvas.save();
    canvas.translate(box.left, box.top + (box.height - advance * scale) / 2);
    canvas.scale(1, scale);
    var top = 0.0;
    // rt 与本字可以使用完全不同的前景色，不能共用外层正文颜色。
    final pen = Paint();
    for (final unit in units) {
      final color = unit.ink.foreground;
      pen.color = color == null
          ? brush.color
          : adapt?.call(color, box) ?? color;
      unit.ink.paint(
        canvas,
        Rect.fromLTWH(0, top, box.width, unit.advance),
        pen,
      );
      top += unit.advance;
    }
    canvas.restore();
  }
}

/// 同一个字在一页里可以同时有普通和加粗两种写法，共用的轮廓只存字形。
class VerticalStyleInk extends VerticalInk {
  const VerticalStyleInk(
    this.inner, {
    required this.size,
    required this.bold,
    required this.italic,
    required this.strike,
    this.shadows,
    required this.foreground,
    required this.link,
  });
  final VerticalInk inner;
  final double size;
  final bool bold, italic, strike;
  final List<Shadow>? shadows;
  @override
  final bool link;
  @override
  final Color? foreground;
  @override
  double get em => size;
  @override
  double get sideSpace => inner.sideSpace;
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) {
    // 原生轮廓与 Flutter 文本走不同路径。固定字重的轮廓用细描边加粗，
    // 横躺西文和回退字体已由 TextPainter 处理粗斜体。
    for (final shadow in shadows ?? const <Shadow>[]) {
      final pos = cell.shift(Offset(-shadow.offset.dy, shadow.offset.dx));
      final blur = shadow.blurRadius > 0;
      if (blur) {
        final sigma = shadow.blurSigma;
        canvas.saveLayer(
          pos.inflate(4 * sigma + size),
          Paint()
            ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        );
      }
      inner.paint(
        canvas,
        pos,
        Paint()
          ..color = shadow.color == const Color(0x00000000)
              ? brush.color
              : shadow.color,
      );
      if (blur) canvas.restore();
    }
    if (inner is VerticalOutlineInk && (italic || bold)) {
      canvas.save();
      if (italic) {
        canvas.translate(cell.center.dx, cell.center.dy);
        canvas.skew(-.16, 0);
        canvas.translate(-cell.center.dx, -cell.center.dy);
      }
      if (bold) {
        inner.paint(
          canvas,
          cell,
          Paint()
            ..color = brush.color
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = size * .036 / (inner as VerticalOutlineInk).scale,
        );
      }
      inner.paint(canvas, cell, brush);
      canvas.restore();
    } else {
      inner.paint(canvas, cell, brush);
    }
    if (strike) {
      canvas.drawLine(
        Offset(cell.center.dx, cell.top),
        Offset(cell.center.dx, cell.bottom),
        Paint()
          ..color = brush.color
          ..strokeWidth = math.max(.75, size * .045),
      );
    }
  }
}

class VerticalPaddingInk extends VerticalInk {
  const VerticalPaddingInk(this.inner, this.before, this.after, this.extra);
  final VerticalInk inner;
  final double before, after, extra;
  @override
  double get em => inner.em;
  @override
  double get sideSpace => inner.sideSpace + extra;
  @override
  Color? get foreground => inner.foreground;
  @override
  bool get link => inner.link;
  Rect content(Rect cell) => Rect.fromLTRB(
    cell.left,
    cell.top + before,
    cell.right,
    cell.bottom - after,
  );
  @override
  void paint(Canvas canvas, Rect cell, Paint brush) =>
      inner.paint(canvas, content(cell), brush);
}
