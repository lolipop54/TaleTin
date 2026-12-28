import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:taletin/core/diagnostics/app_errors.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import 'settings_slider_wave.dart';

/// 数值始终显示在滑块内；保存期间保持拖动预览，避免先跳回旧值。
enum SliderLabelPosition { above, left }

class SettingsSlider extends StatefulWidget {
  const SettingsSlider({
    super.key,
    required this.label,
    this.labelPosition = SliderLabelPosition.left,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.format,
    required this.save,
    this.leading,
    this.trailing,
    this.compact = false,
    this.backgroundColor,
    this.showNumber = true,
    this.onPreview,
    this.thumbRadius,
    this.trackThickness,
    this.progressColor,
    this.showProgress = true,
    this.labelStyle,
    this.numberStyle,
    this.disableWhileSaving = true,
  });
  final String label;
  final SliderLabelPosition labelPosition;
  final double value, min, max;
  final int divisions;
  final String Function(double) format;
  final Future<void> Function(double)? save;
  final Widget? leading, trailing;

  /// 阅读面板使用细轨道，颜色由面板纸张底色调和。
  final bool compact;
  final Color? backgroundColor;
  final bool showNumber;

  /// 拖动中的即时效果；松手仍只保存一次，完成后撤销临时值。
  final ValueChanged<double?>? onPreview;

  /// 圆形拖动块的半径；不传就按里面数字的大小自动算（面板 13~32、设置页 18~32）。
  /// 数字必须装得进圆里，所以传得比数字需要的半径还小时会被抬上去。
  final double? thumbRadius;

  /// 拖动条（圆角长条）的粗细；不传就按拇指半径推：面板 1.5 倍、设置页 2 倍。
  final double? trackThickness;

  /// 圆块左侧「已经拖到哪」这一段的颜色；不传就按轨道色往文字色再调深一档。
  final Color? progressColor;

  /// 是否画圆块左侧的进度段（默认画）。设置页那种整条平色的浅灰轨道可以关掉。
  final bool showProgress;

  final TextStyle? labelStyle;
  final TextStyle? numberStyle;

  /// 阅读进度允许新拖动接管尚未完成的跳转；普通设置保存时仍禁用重复输入。
  final bool disableWhileSaving;

  @override
  State<SettingsSlider> createState() => _SettingsSliderState();
}

class _SettingsSliderState extends State<SettingsSlider>
    with TickerProviderStateMixin {
  double? _preview;
  bool _saving = false;
  bool _dragging = false;
  Offset? _pointerDown;
  late final _wave = SettingsSliderWave(this);
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.value,
  )..addListener(_positionChanged);
  Future<void> _settling = Future.value();
  int _request = 0;

  void _positionChanged() {
    _wave.updateTap(_position.value, _position.lastElapsedDuration);
    setState(() {});
  }

  double _snap(double value) {
    final step = (widget.max - widget.min) / widget.divisions;
    return (widget.min + ((value - widget.min) / step).round() * step).clamp(
      widget.min,
      widget.max,
    );
  }

  @override
  void dispose() {
    _wave.dispose();
    _position.dispose();
    super.dispose();
  }

  void _change(double value) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (!_dragging) value = _snap(value);
    _request++;
    if (_preview == null) _position.value = widget.value;
    final from = _position.value;
    setState(() => _preview = value);
    // 进度段和圆块读取同一逐帧值，避免一个已到触点、另一个还在路上。
    if (_dragging || reduced) {
      _position.value = value;
      if (_pointerDown != null && !reduced) {
        // 从点击转为拖动时，按屏幕上的位置计算位移，避免从尚未到达的目标反向起浪。
        _wave.drag((value - from) / (widget.max - widget.min));
      }
    } else {
      if (_pointerDown != null) {
        _wave.beginTap(from, value, widget.max - widget.min);
      } else {
        _wave.endTap();
      }
      _settling = _animateTo(value);
    }
    widget.onPreview?.call(value);
  }

  void _releaseWave(PointerEvent event) {
    // _dragging 留给原有的 onChangeEnd 判断松手时是否需要对齐步长。
    _wave.release();
    if (event is PointerUpEvent && !_dragging) {
      // 滚动列表里的轻点可能直到抬手事件分发完才被 Slider 认领。
      // 保留到本次事件结束，后续键盘调节仍不触发叠浪。
      final down = _pointerDown;
      scheduleMicrotask(() {
        if (identical(_pointerDown, down)) _pointerDown = null;
      });
    } else {
      _pointerDown = null;
    }
  }

  Future<void> _animateTo(double value) async {
    try {
      await _position
          .animateTo(
            value,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
          )
          .orCancel;
    } on TickerCanceled {
      // 拖动会接管点击动画；页面关闭时也不再等待旧动画。
    }
  }

  Future<void> _save(double value) async {
    final request = ++_request;
    value = _snap(value);
    setState(() {
      _saving = true;
      _preview = value;
    });
    if (_dragging ||
        MediaQuery.disableAnimationsOf(context) ||
        !_position.isAnimating) {
      _position.value = value;
    }
    // 松手沿用按下时开始的运动，不从半途重新缓出；末帧再对齐保存的步长。
    try {
      await widget.save!(value);
    } catch (appError, appStack) {
      AppErrors.report(
        appError,
        appStack,
        operation: '设置未保存，请重试',
        notify: false,
      );
      if (mounted && request == _request) {
        AppErrors.report(appError, appStack, operation: '设置未保存，请重试');
      }
    } finally {
      // 保存可能立即完成，仍等这一次点击运动完成才撤销预览。
      await _settling;
      if (mounted && request == _request) {
        _position.value = value;
        widget.onPreview?.call(null);
        setState(() {
          _saving = false;
          _preview = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    if (widget.save == null || MediaQuery.disableAnimationsOf(context)) {
      _wave.reset();
    }
    final value = (_preview == null ? widget.value : _position.value).clamp(
      widget.min,
      widget.max,
    );
    final enabled =
        widget.save != null && !(_saving && widget.disableWhileSaving);
    final background = widget.backgroundColor;
    final thumbColor = background == null
        ? c.surface
        : Color.lerp(background, c.surface, .45)!;
    final numberStyle =
        widget.numberStyle ??
        TextStyle(
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontSize: widget.compact ? 10 : 13,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: widget.save == null ? c.textMuted : c.textPrimary,
        );
    TextPainter measure(double v) => TextPainter(
      text: TextSpan(
        text: widget.showNumber ? widget.format(v) : '',
        style: numberStyle,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final number = measure(value);
    final lower = measure(widget.min), upper = measure(widget.max);
    // 尺寸只由范围和系统字号决定，拖动时数字变化不能带动下方设置移动。
    final textRadius =
        math.max(
          math.max(lower.width, upper.width),
          math.max(lower.height, upper.height),
        ) /
        2;
    final radius = math.max(
      widget.thumbRadius ??
          (textRadius + (widget.compact ? 2 : 8)).clamp(
            widget.compact ? 13.0 : 18.0,
            32.0,
          ),
      // 数字要装得进圆里：传了更小的半径时按数字需要的最小值走。
      textRadius + 1,
    );
    lower.dispose();
    upper.dispose();
    final trackHeight =
        widget.trackThickness ?? (widget.compact ? radius * 1.5 : radius * 2);
    final control = Slider(
      // 手柄可以覆盖两侧标识，边缘对应真正的最小/最大值。
      // 留白属于轨道几何，不属于命中区域；端点圆块外半边也能按下拖动。
      padding: EdgeInsets.zero,
      value: value,
      min: widget.min,
      max: widget.max,
      // 不让 Slider 再做独立位移动画；离散步长只在松手保存时处理。
      divisions: null,
      semanticFormatterCallback: widget.format,
      onChanged: enabled ? _change : null,
      onChangeEnd: enabled ? _save : null,
    );
    final slider = SizedBox(
      height: SettingsSliderTrack.heightFor(radius),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 轨道 + 圆块左侧的进度段。进度段画在两端图标下面、圆块下面：
          // 圆块在最上层（它要能盖住两端的图标），所以不能借 Slider 自己的
          // activeTrack 来画，否则进度色会连着图标一起涂掉。
          SettingsSliderTrack(
            thickness: trackHeight,
            thumbRadius: radius,
            backgroundColor: background,
            progressColor: widget.progressColor,
            fraction: !widget.showProgress
                ? null
                : widget.max > widget.min
                ? (value - widget.min) / (widget.max - widget.min)
                : 0,
          ),
          if (widget.leading != null || widget.trailing != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [?widget.leading, const Spacer(), ?widget.trailing],
              ),
            ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 0,
              trackShape: _InsetTrack(radius),
              activeTrackColor: Colors.transparent,
              inactiveTrackColor: Colors.transparent,
              disabledActiveTrackColor: Colors.transparent,
              disabledInactiveTrackColor: Colors.transparent,
              thumbColor: thumbColor,
              disabledThumbColor: thumbColor,
              overlayShape: SliderComponentShape.noOverlay,
              tickMarkShape: SliderTickMarkShape.noTickMark,
              showValueIndicator: ShowValueIndicator.never,
              thumbShape: _NumberThumb(
                number,
                radius,
                thumbColor,
                c.scrim.withValues(alpha: widget.compact ? .1 : .4),
                trackHeight,
                _wave,
              ),
            ),
            child: Semantics(
              label: widget.label,
              child: Listener(
                onPointerDown: (event) {
                  _dragging = false;
                  _pointerDown = event.localPosition;
                },
                onPointerMove: (event) {
                  if (_pointerDown != null &&
                      (event.localPosition - _pointerDown!).distance > 2) {
                    _dragging = true;
                  }
                },
                onPointerUp: _releaseWave,
                onPointerCancel: _releaseWave,
                child: RepaintBoundary(
                  // Flutter 即便关闭提示也会创建数值浮层。Windows 让它和滑块
                  // 一起淡入、卸载，避免向 AXTree 提交没有父节点的浮层。
                  // https://github.com/flutter/flutter/issues/190357
                  child: defaultTargetPlatform == TargetPlatform.windows
                      ? Overlay.wrap(
                          alwaysSizeToContent: true,
                          clipBehavior: Clip.none,
                          child: control,
                        )
                      : control,
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (widget.label.isEmpty) return slider;
    final label = Text(
      widget.label,
      style: widget.labelStyle ?? GtText.body(c.textPrimary),
    );
    return widget.labelPosition == SliderLabelPosition.above
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [label, const SizedBox(height: 8), slider],
          )
        : Row(
            children: [
              SizedBox(
                width:
                    MediaQuery.textScalerOf(context).scale(14).clamp(14, 22) *
                        4 +
                    12,
                child: label,
              ),
              Expanded(child: slider),
            ],
          );
  }
}

/// 普通滑块填到圆块中心。单独显示扫描进度时没有圆块，用整条宽度表示 0～100%。
class SettingsSliderTrack extends StatelessWidget {
  const SettingsSliderTrack({
    super.key,
    required this.thickness,
    required this.fraction,
    this.thumbRadius = 0,
    this.backgroundColor,
    this.progressColor,
  });

  final double thickness, thumbRadius;
  final double? fraction;
  final Color? backgroundColor, progressColor;

  static double heightFor(double radius) => math.max(36.0, radius * 2 + 8);

  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    final track = backgroundColor == null
        ? c.subtle
        : Color.lerp(backgroundColor, c.textPrimary, .06)!;
    final fill = progressColor ?? Color.lerp(track, c.textPrimary, .16)!;
    final ends = BorderRadius.circular(thickness / 2);
    return LayoutBuilder(
      builder: (context, constraints) {
        final travel = math.max(0.0, constraints.maxWidth - thumbRadius * 2);
        final bar = Stack(
          alignment: Alignment.center,
          children: [
            Container(
              height: thickness,
              decoration: BoxDecoration(color: track, borderRadius: ends),
            ),
            if (fraction case final progress?)
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  key: const ValueKey('slider-progress'),
                  width: thumbRadius + travel * progress.clamp(0.0, 1.0),
                  height: thickness,
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: thumbRadius == 0
                        ? null
                        : BorderRadius.horizontal(left: ends.topLeft),
                  ),
                ),
              ),
          ],
        );
        return thumbRadius == 0
            ? ClipRRect(borderRadius: ends, child: bar)
            : bar;
      },
    );
  }
}

class _InsetTrack extends RoundedRectSliderTrackShape {
  const _InsetTrack(this.radius);
  final double radius;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => Rect.fromLTWH(
    offset.dx + radius,
    offset.dy + parentBox.size.height / 2,
    math.max(0, parentBox.size.width - radius * 2),
    0,
  );
}

class _NumberThumb extends SliderComponentShape {
  const _NumberThumb(
    this.number,
    this.radius,
    this.color,
    this.shadow,
    this.trackHeight,
    this.wave,
  );
  final TextPainter number;
  final double radius, trackHeight;
  final Color color, shadow;
  final SettingsSliderWave wave;
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final shape = wave.outline(
      slider: parentBox,
      center: center,
      value: value,
      direction: textDirection,
      radius: radius,
      trackHeight: trackHeight,
    );
    final paint = Paint()..color = color;
    if (shape == null) {
      canvas.drawShadow(
        Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
        shadow,
        1.5,
        false,
      );
      canvas.drawCircle(center, radius, paint);
    } else {
      canvas.drawShadow(shape, shadow, 1.5, false);
      canvas.drawPath(shape, paint);
    }
    number.paint(canvas, center - Offset(number.width / 2, number.height / 2));
  }
}
