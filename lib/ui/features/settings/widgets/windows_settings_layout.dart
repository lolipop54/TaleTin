import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/brush_section_title.dart';
import '../../../core/widgets/main_page_heading.dart';
import 'settings_heading.dart';

enum SettingsCategory {
  appearance('外观'),
  reading('阅读'),
  data('数据'),
  about('关于');

  const SettingsCategory(this.label);
  final String label;
}

typedef SettingsEntriesBuilder = List<Widget> Function(
  BuildContext,
  SettingsCategory,
);

/// 导航铺满标题下方；首页按整个区域排卡片，子页在同一区域内靠左限宽。
class WindowsSettingsPane extends InheritedWidget {
  const WindowsSettingsPane._({required this.entries, required super.child});

  final SettingsEntriesBuilder entries;
  static double _singleColumnWidth(BuildContext context) =>
      GtSize.desktopTwoColumnMinWidth *
      MediaQuery.textScalerOf(context).scale(1);

  static double detailWidth(BuildContext context, double available) =>
      math.min(available, _singleColumnWidth(context));

  static bool contains(BuildContext context) =>
      context.getInheritedWidgetOfExactType<WindowsSettingsPane>() != null;

  @override
  bool updateShouldNotify(WindowsSettingsPane oldWidget) =>
      oldWidget.entries != entries;
}

class WindowsSettingsLayout extends StatefulWidget {
  const WindowsSettingsLayout({super.key, required this.entries});

  final SettingsEntriesBuilder entries;

  @override
  State<WindowsSettingsLayout> createState() => _WindowsSettingsLayoutState();
}

class _WindowsSettingsLayoutState extends State<WindowsSettingsLayout> {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final theme = Theme.of(context);
    final titleStyle = GtText.pageTitle(colors.textPrimary)
        .copyWith(fontSize: 22);
    final paneTheme = theme.copyWith(
      scaffoldBackgroundColor: colors.surface,
      appBarTheme: theme.appBarTheme.copyWith(
        backgroundColor: colors.surface,
        centerTitle: false,
        titleTextStyle:
            theme.appBarTheme.titleTextStyle?.merge(titleStyle) ?? titleStyle,
      ),
    );

    final layout = WindowsMainPageLayout(
      heading: settingsHeading,
      child: Padding(
        padding: const EdgeInsets.only(bottom: GtSpacing.s5),
        child: Theme(
          data: paneTheme,
          child: WindowsSettingsPane._(
            entries: widget.entries,
            child: NavigatorPopHandler<void>(
              enabled: TickerMode.valuesOf(context).enabled,
              onPopWithResult: (_) => _navigator.currentState!.maybePop(),
              child: Navigator(
                key: _navigator,
                onGenerateRoute: (settings) => MaterialPageRoute<void>(
                  settings: settings,
                  builder: (_) => const _SettingsHome(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // 切换主页时只截取当前分支。把底色也画进截图，避免两页的透明插画叠色。
    return ColoredBox(color: theme.scaffoldBackgroundColor, child: layout);
  }
}

class _SettingsHome extends StatelessWidget {
  const _SettingsHome();

  static const _shadowDepth = 4.0;

  @override
  Widget build(BuildContext context) {
    final pane = context
        .dependOnInheritedWidgetOfExactType<WindowsSettingsPane>()!;
    final colors = context.gtColors;
    final shape = _paneShape(colors.home.divider);
    final cardDecoration = BoxDecoration(
      borderRadius: shape.borderRadius,
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark ? .24 : .05,
          ),
          offset: const Offset(0, _shadowDepth),
        ),
      ],
    );
    Widget card(SettingsCategory category) => DecoratedBox(
      decoration: cardDecoration,
      child: Material(
        color: colors.surface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                constraints: const BoxConstraints(minHeight: kToolbarHeight),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.centerLeft,
                child: BrushSectionTitle(category.label),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                child: Column(children: pane.entries(context, category)),
              ),
            ],
          ),
        ),
      ),
    );

    Widget column(List<SettingsCategory> categories) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: GtSpacing.s5,
      children: [for (final category in categories) card(category)],
    );

    return LayoutBuilder(
      builder: (context, box) {
        final twoColumns =
            box.maxWidth >= WindowsSettingsPane._singleColumnWidth(context);
        return SingleChildScrollView(
          // 给最后一张卡片的底影留出滚动范围。
          padding: const EdgeInsets.only(bottom: _shadowDepth),
          // 宽窗的每列按自己的卡片高度向下排，阅读项增减时不挤开左列。
          child: twoColumns
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: GtSpacing.s5,
                  children: [
                    Expanded(
                      child: column(const [
                        SettingsCategory.appearance,
                        SettingsCategory.data,
                      ]),
                    ),
                    Expanded(
                      child: column(const [
                        SettingsCategory.reading,
                        SettingsCategory.about,
                      ]),
                    ),
                  ],
                )
              : column(SettingsCategory.values),
        );
      },
    );
  }
}

RoundedRectangleBorder _paneShape(Color border) => RoundedRectangleBorder(
  borderRadius: BorderRadius.circular(12),
  side: BorderSide(color: border),
);

class WindowsSettingsDetail extends StatelessWidget {
  const WindowsSettingsDetail({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    // 淡入时整块背景接替首页，只有正文所在的部分绘制面板和边框。
    return ColoredBox(
      color: colors.canvas,
      child: LayoutBuilder(
        builder: (context, box) {
          final size = Size(
            WindowsSettingsPane.detailWidth(context, box.maxWidth),
            box.maxHeight,
          );
          // 图库和许可页也使用表单实际宽度来决定列数和分栏。
          return Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: size,
              child: Material(
                color: colors.surface,
                shape: _paneShape(colors.borderSubtle),
                clipBehavior: Clip.antiAlias,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: size),
                  child: child,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
