import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/gt_tokens.dart';
import 'brush_section_title.dart';

/// 安卓书架和 Windows 侧栏共用 Salsa 字标，随界面文字色切换明暗。
class TaleTinWordmark extends StatelessWidget {
  const TaleTinWordmark({super.key, this.sidebarWidth});

  static const asset = AssetImage('assets/pics/taletin_wordmark.png');
  final double? sidebarWidth;

  @override
  Widget build(BuildContext context) {
    final sidebar = sidebarWidth != null;
    const titleSize = GtSize.mainPageTitle;
    final scale = sidebar
        ? 1.0
        : MediaQuery.textScalerOf(context).scale(titleSize) / titleSize;
    final image = Image(
      image: asset,
      semanticLabel: 'TaleTin',
      width: sidebarWidth ?? 96 * scale,
      height: sidebar ? 32 : titleSize * GtSize.mainTitleLineHeight * scale,
      fit: sidebar ? BoxFit.contain : BoxFit.fitWidth,
      color: context.gtColors.textPrimary,
      colorBlendMode: BlendMode.srcIn,
    );
    // 手机按字标的实际笔画对齐原来的文字起点和基线，侧栏保留图片留白。
    return sidebar
        ? image
        : Transform.translate(
            offset: const Offset(-1.5, 1.5) * scale,
            child: image,
          );
  }
}

abstract final class MainHeaderArt {
  // 预览里的裁切、渐隐和明暗已保存在透明图中，三个主页共用。
  static const light = AssetImage('assets/pics/header_pages.png');
  static const dark = AssetImage('assets/pics/header_pages_dark.png');

  static Future<void> prepare(BuildContext context) async {
    await Future.wait([
      precacheImage(light, context),
      precacheImage(dark, context),
      precacheImage(TaleTinWordmark.asset, context),
      precacheImage(BrushSectionTitle.stroke, context),
    ]);
  }
}

class MainHeaderBackground extends StatelessWidget {
  const MainHeaderBackground({
    super.key,
    this.shelf = false,
    required this.child,
  });

  final bool shelf;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        // 书架标题行已贴边，另外两页要抵消标题内边距，确保切页时插画不动。
        Positioned(
          top: shelf ? 0 : -GtSpacing.s5,
          right: shelf || windows ? 0 : -GtSpacing.s5,
          left: 0,
          height: 72,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.topRight,
              child: Image(
                image: dark ? MainHeaderArt.dark : MainHeaderArt.light,
                width: 280,
                height: 72,
                alignment: Alignment.topRight,
                fit: BoxFit.contain,
                excludeFromSemantics: true,
                gaplessPlayback: true,
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class MainPageHeading extends StatelessWidget {
  const MainPageHeading({super.key, required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => MainHeaderBackground(
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Align(
        alignment: Alignment.topLeft,
        child: Text(
          title,
          style: GtText.mainPageTitle(context.gtColors.textPrimary),
        ),
      ),
    ),
  );
}

/// Windows 切换统计、设置或打开设置子页时，页头停在同一位置。
class WindowsMainPageLayout extends StatelessWidget {
  const WindowsMainPageLayout({
    super.key,
    required this.heading,
    required this.child,
    this.maxContentWidth = double.infinity,
  });

  final MainPageHeading heading;
  final Widget child;
  final double maxContentWidth;

  // 以扣除导航栏后的可用宽度为准，书架与另外两页同时切换边距。
  static double horizontalInset(double width) =>
      width >= GtSize.desktopTwoColumnMinWidth ? GtSpacing.s8 : GtSpacing.s4;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: LayoutBuilder(
      builder: (context, constraints) {
        // 超宽窗只增加正文两侧和标题左侧的留白，插画仍能伸到窗口最右边。
        final width = constraints.maxWidth;
        final edge = math.max(
          horizontalInset(width),
          (width - maxContentWidth) / 2,
        );
        return Padding(
          padding: EdgeInsets.only(left: edge, top: GtSpacing.s5),
          child: Column(
            children: [
              heading,
              const SizedBox(height: GtSpacing.s4),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: edge),
                  child: child,
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
