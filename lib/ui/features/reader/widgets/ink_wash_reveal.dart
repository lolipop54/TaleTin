import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 目标页和页码共用烧口遮罩。
class InkWashReveal extends StatefulWidget {
  const InkWashReveal({
    super.key,
    required this.center,
    required this.radius,
    required this.child,
    this.invert = false,
  });

  final Offset center;
  final double radius;
  final Widget child;
  final bool invert;

  static const _edge = 44.0;
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  static Future<void> warmUp() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'assets/shaders/ink_wash.frag',
      );
      InkWashPaper._program = await ui.FragmentProgram.fromAsset(
        'assets/shaders/ink_wash_paper.frag',
      );
      _InkWashScorchState._program = await ui.FragmentProgram.fromAsset(
        'assets/shaders/ink_wash_scorch.frag',
      );
      InkWashPaper._copyProgram = await ui.FragmentProgram.fromAsset(
        'assets/shaders/ink_wash_page_copy.frag',
      );
    } on Exception {
      // 无法加载着色器时仍保留可跟手的圆形软边。
    }
  }

  static double fullRadius(Size size, Offset center) =>
      Offset(
        math.max(center.dx.abs(), (size.width - center.dx).abs()),
        math.max(center.dy.abs(), (size.height - center.dy).abs()),
      ).distance +
      _edge;

  @override
  State<InkWashReveal> createState() => _InkWashRevealState();
}

class _InkWashRevealState extends State<InkWashReveal> {
  // 同一次预览不在着色器加载完成时突然换边缘，而且不与下一次手势共用参数。
  late final _shader = InkWashReveal._program?.fragmentShader();

  ui.Shader _mask(Rect bounds, Offset center, double radius) {
    final shader = _shader;
    if (shader != null) {
      return shader
        ..setFloat(0, center.dx)
        ..setFloat(1, center.dy)
        ..setFloat(2, radius)
        ..setFloat(3, InkWashReveal._edge)
        ..setFloat(4, widget.invert ? 1 : 0);
    }
    final inside = widget.invert ? Colors.transparent : Colors.white;
    final outside = widget.invert ? Colors.white : Colors.transparent;
    if (radius <= 0) {
      return ui.Gradient.radial(center, 1, [outside, outside]);
    }
    if (radius >= InkWashReveal.fullRadius(bounds.size, center)) {
      return ui.Gradient.radial(center, 1, [inside, inside]);
    }
    final edge = math.min(radius * 0.30, InkWashReveal._edge * 0.55);
    return ui.Gradient.radial(
      center,
      radius + edge,
      [inside, inside, outside],
      [0, (radius - edge) / (radius + edge), 1],
    );
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.center;
    final radius = widget.radius;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      // 让渲染层收到这一帧的半径。相等的方法引用会被当成参数没变。
      shaderCallback: (bounds) => _mask(bounds, center, radius),
      child: widget.child,
    );
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }
}

/// 两张和仿真翻页同尺寸的原分辨率纸面。正文范围由整页矩形决定。
class InkWashPaper {
  InkWashPaper(ui.Image current, ui.Image target, Color paper)
    : _current = current,
      _target = target,
      _shader = _program!.fragmentShader() {
    _shader
      ..setFloat(6, paper.computeLuminance() < .35 ? 1 : 0)
      ..setImageSampler(0, _current, filterQuality: FilterQuality.low)
      ..setImageSampler(1, _target, filterQuality: FilterQuality.low);
    _paint.shader = _shader;
    for (final (index, shader) in _copies.indexed) {
      shader
        ..setFloat(4, index.toDouble())
        ..setImageSampler(0, _current, filterQuality: FilterQuality.low)
        ..setImageSampler(1, _target, filterQuality: FilterQuality.low);
    }
  }

  static ui.FragmentProgram? _program, _copyProgram;
  static bool get isReady => _program != null;
  final ui.Image _current, _target;
  final ui.FragmentShader _shader;
  final Paint _paint = Paint();
  final _copies = [
    if (_copyProgram case final program?) ...[
      program.fragmentShader(),
      program.fragmentShader(),
    ],
  ];
  final Paint _copyPaint = Paint();

  void paint(
    Canvas canvas,
    Size size,
    Offset center,
    double radius, {
    double? leafWidth,
    double leafLeft = 0,
  }) {
    _shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, center.dx)
      ..setFloat(3, center.dy)
      ..setFloat(4, radius)
      ..setFloat(5, InkWashReveal._edge)
      ..setFloat(7, leafLeft + (leafWidth ?? size.width))
      ..setFloat(8, leafLeft);
    final page = Offset.zero & size;
    if (_copies.isEmpty) {
      canvas.drawRect(page, _paint);
      return;
    }
    for (final shader in _copies) {
      shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, leafLeft)
        ..setFloat(3, leafLeft + (leafWidth ?? size.width));
    }
    // 沿长边分段。最近、最远距离均按整段计算，给 GPU 浮点误差留 1 像素余量。
    // 104 和 136 是原材质两侧直接返回页图的距离，包含最远的纸灰。
    final horizontal = size.width >= size.height;
    final extent = horizontal ? size.width : size.height;
    final along = horizontal ? center.dx : center.dy;
    final across = horizontal ? center.dy : center.dx;
    final crossExtent = horizontal ? size.height : size.width;
    final nearCross = math.max(0.0, math.max(-across, across - crossExtent));
    final farCross = math.max(across.abs(), (crossExtent - across).abs());
    final outer = radius + 105;
    final inner = radius - 137;
    int material(double lo, double hi) {
      final near = math.max(0.0, math.max(lo - along, along - hi));
      if (radius <= 0 || near * near + nearCross * nearCross > outer * outer) {
        return 0;
      }
      final far = math.max((along - lo).abs(), (hi - along).abs());
      if (inner > 0 && far * far + farCross * farCross < inner * inner) {
        return 1;
      }
      return 2;
    }

    const strips = 8;
    var start = 0;
    var active = material(0, extent / strips);
    for (var i = 1; i <= strips; i++) {
      final next = i == strips
          ? -1
          : material(extent * i / strips, extent * (i + 1) / strips);
      if (active == next) continue;
      // 连续同类区域只提交一次。裁剪整页绘制，保留原来的纹理坐标和外边缘抗锯齿。
      final clipped = start != 0 || i != strips;
      if (clipped) {
        final lo = start == 0 ? -1.0 : extent * start / strips;
        final hi = i == strips ? extent + 1 : extent * i / strips;
        canvas.save();
        canvas.clipRect(
          horizontal
              ? Rect.fromLTRB(lo, -1, hi, size.height + 1)
              : Rect.fromLTRB(-1, lo, size.width + 1, hi),
          doAntiAlias: false,
        );
      }
      canvas.drawRect(
        page,
        active == 2 ? _paint : (_copyPaint..shader = _copies[active]),
      );
      if (clipped) canvas.restore();
      start = i;
      active = next;
    }
  }

  void dispose() {
    _shader.dispose();
    for (final shader in _copies) {
      shader.dispose();
    }
    _current.dispose();
    _target.dispose();
  }
}

/// 纸面太大或半透明时沿用分层绘制，焦边仍用整页版本的材质。
class InkWashScorch extends StatefulWidget {
  const InkWashScorch(
    this.center,
    this.radius,
    this.paper, {
    super.key,
    this.leafLeft = 0,
  });

  final Offset center;
  final double radius;
  final Color paper;
  final double leafLeft;

  @override
  State<InkWashScorch> createState() => _InkWashScorchState();
}

class _InkWashScorchState extends State<InkWashScorch> {
  static ui.FragmentProgram? _program;
  late final _shader = _program?.fragmentShader();

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader == null) return const SizedBox.shrink();
    return CustomPaint(
      willChange: true,
      painter: _ScorchPainter(
        shader,
        widget.center,
        widget.radius,
        widget.paper,
        widget.leafLeft,
      ),
    );
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }
}

class _ScorchPainter extends CustomPainter {
  const _ScorchPainter(
    this.shader,
    this.center,
    this.radius,
    this.paper,
    this.leafLeft,
  );

  final ui.FragmentShader shader;
  final Offset center;
  final double radius;
  final Color paper;
  final double leafLeft;

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, center.dx)
      ..setFloat(3, center.dy)
      ..setFloat(4, radius)
      ..setFloat(5, paper.computeLuminance() < .35 ? 1 : 0)
      ..setFloat(6, leafLeft);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_ScorchPainter old) =>
      center != old.center ||
      radius != old.radius ||
      paper != old.paper ||
      leafLeft != old.leafLeft;
}

class InkWashPaperPainter extends CustomPainter {
  const InkWashPaperPainter(
    this.paper,
    this.center,
    this.radius, {
    this.leafWidth,
    this.leafLeft = 0,
  });

  final InkWashPaper paper;
  final double? leafWidth;
  final double leafLeft;
  final Offset center;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) => paper.paint(
    canvas,
    size,
    center,
    radius,
    leafWidth: leafWidth,
    leafLeft: leafLeft,
  );

  @override
  bool shouldRepaint(InkWashPaperPainter oldDelegate) =>
      oldDelegate.paper != paper ||
      oldDelegate.leafWidth != leafWidth ||
      oldDelegate.leafLeft != leafLeft ||
      oldDelegate.center != center ||
      oldDelegate.radius != radius;
}
