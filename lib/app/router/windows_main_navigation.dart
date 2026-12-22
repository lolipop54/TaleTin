import 'package:flutter/material.dart';

import '../../ui/core/theme/app_theme.dart';
import '../../ui/core/theme/gt_tokens.dart';
import '../../ui/core/widgets/gt_button.dart';
import '../../ui/core/widgets/main_page_heading.dart';
import 'main_navigation_bar.dart';

class WindowsMainNavigation extends StatelessWidget {
  const WindowsMainNavigation({
    super.key,
    required this.branchIndex,
    required this.onSelect,
    required this.compact,
    required this.selectingBooks,
  });

  final int branchIndex;
  final ValueChanged<int> onSelect;
  final bool compact;
  final bool selectingBooks;

  Widget _icon(BuildContext context, int branch, Color color) => Image(
    image: MainNavigationBar.iconImage(
      MainNavigationBar.icons[MainNavigationBar.branches.indexOf(branch)],
      context,
    ),
    width: 23,
    height: 23,
    color: color,
    colorBlendMode: BlendMode.srcIn,
    excludeFromSemantics: true,
  );

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    // 浅色侧栏的选中条比分组胶囊深一档，深色沿用主题选中色。
    final selectedFill = Theme.of(context).brightness == Brightness.dark
        ? colors.actionPrimary
        : GtPalette.windowsNavSelectedLight;
    const radius = BorderRadius.horizontal(
      right: Radius.circular(GtRadius.pill),
    );
    return SizedBox(
      width: compact ? 82 : 202,
      child: ColoredBox(
        color: colors.canvas,
        child: ListView(
          padding: const EdgeInsets.only(top: 20, bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: SizedBox(
                height: 32,
                child: Padding(
                  // 图片左侧自带 2dp 留白，宽栏的墨迹与导航图标对齐。
                  padding: EdgeInsets.only(left: compact ? 0 : 22),
                  child: Align(
                    alignment: compact
                        ? Alignment.center
                        : Alignment.centerLeft,
                    child: TaleTinWordmark(sidebarWidth: compact ? 68 : 100),
                  ),
                ),
              ),
            ),
            for (final index in const [0, 1, 2])
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: GtButton.raw(
                  key: ValueKey('main-nav-$index'),
                  selected: branchIndex == index,
                  borderRadius: radius,
                  onPressed: selectingBooks ? null : () => onSelect(index),
                  child: Container(
                    height: compact ? 55 : 45,
                    padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 22),
                    decoration: BoxDecoration(
                      color: branchIndex == index
                          ? selectedFill
                          : Colors.transparent,
                      borderRadius: radius,
                    ),
                    child: compact
                        ? Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _icon(
                                context,
                                index,
                                branchIndex == index
                                    ? colors.onPrimary
                                    : colors.textSecondary,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                MainNavigationBar.labelForBranch(index),
                                style: GtText.caption(
                                  branchIndex == index
                                      ? colors.onPrimary
                                      : colors.textPrimary,
                                ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              _icon(
                                context,
                                index,
                                branchIndex == index
                                    ? colors.onPrimary
                                    : colors.textSecondary,
                              ),
                              const SizedBox(width: 12),
                              Text(
                                MainNavigationBar.labelForBranch(index),
                                style: GtText.body(
                                  branchIndex == index
                                      ? colors.onPrimary
                                      : colors.textPrimary,
                                  weight: branchIndex == index
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
