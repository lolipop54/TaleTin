import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../../platform/channels/reading_window.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/theme/paper_bar_colors.dart';

class PaperBarScope extends InheritedWidget {
  const PaperBarScope(this.cache, {required super.child, super.key});
  final PaperBarCache? cache;
  static PaperBarCache? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaperBarScope>()?.cache;
  @override
  bool updateShouldNotify(PaperBarScope old) => cache != old.cache;
}

class ReaderPaperBars extends StatelessWidget {
  const ReaderPaperBars({
    super.key,
    required this.window,
    required this.cache,
    required this.theme,
    required this.status,
    required this.navigation,
    required this.child,
  });
  final ReadingWindow window;
  final PaperBarCache? cache;
  final ReadingTheme theme;
  final bool status, navigation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return PaperBarScope(
      cache,
      child: ValueListenableBuilder<ReadingBarInsets?>(
        valueListenable: window.barInsets,
        child: child,
        builder: (_, native, child) {
          final nav = native?.navigation;
          final bars = (
            top: status ? padding.top : 0.0,
            bottom: navigation ? padding.bottom : 0.0,
            left: navigation && (nav?.left ?? 0) > 0
                ? math.min(padding.left, nav!.left / ratio)
                : 0.0,
            right: navigation && (nav == null || nav.right > 0)
                ? padding.right
                : 0.0,
            statusLeft: status ? padding.left : 0.0,
            statusRight: status ? padding.right : 0.0,
          );
          return _BarRegion(
            cache,
            theme,
            bars,
            native?.legacyNavigation == true && navigation,
            child: child!,
          );
        },
      ),
    );
  }
}

typedef _Insets = ({
  double top,
  double bottom,
  double left,
  double right,
  double statusLeft,
  double statusRight,
});

/// 子页材料在布局时就绪，本帧绘制前同步更新两条色带和系统图标指令；
/// 不因换页重新构建阅读器，不在后续动画帧重复通知 Android。
class _BarRegion extends SingleChildRenderObjectWidget {
  const _BarRegion(
    this.cache,
    this.theme,
    this.insets,
    this.legacy, {
    required super.child,
  });
  final PaperBarCache? cache;
  final ReadingTheme theme;
  final _Insets insets;
  final bool legacy;
  @override
  _RenderBars createRenderObject(BuildContext context) =>
      _RenderBars()..configure(cache, theme, insets, legacy);
  @override
  void updateRenderObject(BuildContext context, _RenderBars renderObject) =>
      renderObject.configure(cache, theme, insets, legacy);
}

class _RenderBars extends RenderAnnotatedRegion<SystemUiOverlayStyle> {
  _RenderBars() : super(value: SystemUiOverlayStyle.dark, sized: true);
  PaperBarCache? _cache;
  ReadingTheme? _theme;
  late _Insets _insets;
  bool _legacy = false;
  int? _nativeColor;
  PaperBarColors? _colors;
  void configure(
    PaperBarCache? cache,
    ReadingTheme theme,
    _Insets insets,
    bool legacy,
  ) {
    if (_theme == theme &&
        _cache == cache &&
        _legacy == legacy &&
        _insets == insets) {
      return;
    }
    if (_cache != cache) {
      _cache?.removeListener(_update);
      _cache = cache;
      cache?.addListener(_update);
    }
    _theme = theme;
    _insets = insets;
    _legacy = legacy;
    _update();
  }

  void _setLegacy(int? color) {
    if (_nativeColor == color) return;
    _nativeColor = color;
    unawaited(
      ReadingWindow.channel.invokeMethod<void>('legacyNavigationColor', color),
    );
  }

  void _update() {
    final colors = _cache?.value;
    _colors = colors;
    final base = _theme!.isNight
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    if (colors == null) {
      value = base;
      _setLegacy(null);
    } else {
      final top = colors.top;
      var bottom = colors.bottom;
      // 老系统只画白键，浅底保留原来的色相，压到白键可以辨认的亮度。
      if (_legacy && bottom.computeLuminance() > .30) {
        var low = 0, high = 255;
        while (high - low > 1) {
          final mid = (low + high) ~/ 2;
          final shade = Color.alphaBlend(Color.fromARGB(mid, 0, 0, 0), bottom);
          if (shade.computeLuminance() > .30) {
            low = mid;
          } else {
            high = mid;
          }
        }
        bottom = Color.alphaBlend(Color.fromARGB(high, 0, 0, 0), bottom);
      }
      _colors = (top: top, bottom: bottom);
      value = base.copyWith(
        statusBarColor: top,
        systemNavigationBarColor: bottom,
        systemNavigationBarDividerColor: bottom,
        statusBarIconBrightness: top.computeLuminance() > .179
            ? Brightness.dark
            : Brightness.light,
        systemNavigationBarIconBrightness:
            !_legacy && bottom.computeLuminance() > .179
            ? Brightness.dark
            : Brightness.light,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarContrastEnforced: false,
      );
      _setLegacy(_legacy ? bottom.toARGB32() : null);
    }
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = _colors;
    if (c != null) {
      final rect = offset & size;
      final paint = Paint()..color = c.top;
      void band(double x, double y, double width, double height) {
        if (width > 0 && height > 0) {
          context.canvas.drawRect(Rect.fromLTWH(x, y, width, height), paint);
        }
      }

      band(rect.left, rect.top, rect.width, _insets.top);
      band(rect.left, rect.top, _insets.statusLeft, rect.height);
      band(
        rect.right - _insets.statusRight,
        rect.top,
        _insets.statusRight,
        rect.height,
      );
      paint.color = c.bottom;
      band(rect.left, rect.bottom - _insets.bottom, rect.width, _insets.bottom);
      band(rect.left, rect.top, _insets.left, rect.height);
      band(rect.right - _insets.right, rect.top, _insets.right, rect.height);
    }
    super.paint(context, offset);
  }

  @override
  void dispose() {
    _cache?.removeListener(_update);
    _setLegacy(null);
    super.dispose();
  }
}
