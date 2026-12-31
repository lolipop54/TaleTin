import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_icon.dart';
import '../view_models/bookshelf_view_model.dart';
import '../../../core/widgets/gt_round_action_button.dart';

/// 排序与布局共用一个弹出菜单；排序沿用保存成功后才更新书架的规则。
class ShelfMoreMenu extends ConsumerStatefulWidget {
  const ShelfMoreMenu({super.key});

  @override
  ConsumerState<ShelfMoreMenu> createState() => _ShelfMoreMenuState();
}

class _ShelfMoreMenuState extends ConsumerState<ShelfMoreMenu> {
  bool _menuActive = false;

  void _setMenuActive(bool active) {
    if (_menuActive != active) setState(() => _menuActive = active);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final shelf = ref.watch(bookshelfProvider);
    final vm = ref.read(bookshelfProvider.notifier);
    return FPopoverMenu(
      // Forui 在动画结束后通知。点外部、选中选项、Esc 和系统返回都在收起完成后放行。
      control: FPopoverControl.managed(onChange: _setMenuActive),
      // 透明遮挡层拦住整次外部点击；放到根弹层后也能覆盖底部主导航。
      overlayLocation: OverlayChildLocation.rootOverlay,
      cutout: false,
      hideRegion: FPopoverHideRegion.anywhere,
      style: FPopoverMenuStyleDelta.delta(
        barrierFilter: () => _transparentBarrier,
        itemGroupStyle: const FItemGroupStyleDelta.delta(spacing: GtSpacing.s0),
      ),
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      divider: FItemDivider.full,
      menuBuilder: (menuContext, controller, _) => [
        FItemGroup(
          children: [
            _heading('排序', colors),
            for (final (sort, label) in const [
              (ShelfSort.title, '按文件名'),
              (ShelfSort.imported, '按导入时间'),
              (ShelfSort.recent, '按最近阅读'),
            ])
              _option(
                key: ValueKey('shelf-sort-${sort.name}'),
                label: label,
                selected: shelf.sort == sort,
                colors: colors,
                enabled: !shelf.savingSort,
                onPressed: () async {
                  try {
                    await vm.setSort(sort);
                    if (context.mounted) await controller.hide();
                  } catch (appError, appStack) {
                    AppErrors.report(
                      appError,
                      appStack,
                      operation: '排序设置未保存',
                      notify: false,
                    );
                    if (context.mounted) {
                      AppErrors.report(
                        appError,
                        appStack,
                        operation: '排序设置未保存',
                      );
                    }
                  }
                },
              ),
          ],
        ),
        FItemGroup(
          children: [
            _heading('布局', colors),
            for (final (layout, label, icon) in const [
              (ShelfLayout.grid, '网格布局', GtIcons.grid),
              (ShelfLayout.list, '列表布局', GtIcons.list),
              (ShelfLayout.spine, '立体书架', GtIcons.spineShelf),
            ])
              _option(
                key: ValueKey('shelf-layout-${layout.name}'),
                label: label,
                icon: icon,
                selected: shelf.layout == layout,
                colors: colors,
                enabled: !shelf.savingLayout,
                onPressed: () async {
                  try {
                    // 布局先存库，成功后才切换并收起菜单；失败保留原布局。
                    await vm.setLayout(layout);
                    if (context.mounted) await controller.hide();
                  } catch (appError, appStack) {
                    AppErrors.report(appError, appStack, operation: '布局设置未保存');
                  }
                },
              ),
          ],
        ),
      ],
      builder: (context, controller, _) => PopScope(
        canPop: !_menuActive,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _menuActive) controller.hide();
        },
        child: GtRoundActionButton(
          key: const ValueKey('shelf-more'),
          tooltip: '更多',
          icon: GtIcons.moreVertical,
          onPressed: () {
            // 弹层没有独立路由，从打开的第一帧起就要拦住返回，避免主页开始计数。
            _setMenuActive(true);
            controller.toggle();
          },
        ),
      ),
    );
  }

  static ColorFilter _transparentBarrier(BuildContext context, double value) =>
      const ColorFilter.mode(Colors.transparent, BlendMode.srcOver);

  FItem _heading(String label, GtColors colors) => FItem.raw(
    key: ValueKey('shelf-menu-heading-$label'),
    enabled: false,
    semanticsButton: false,
    // 分区名不是禁用的选项，明确取消 Forui 禁用状态的灰底和大内边距。
    style: const FItemStyleDelta.delta(
      backgroundColor: FVariants.all(Colors.transparent),
      contentDecoration: FVariants.all(BoxDecoration()),
      rawContentStyle: FRawItemContentStyleDelta.delta(
        padding: EdgeInsetsGeometryDelta.value(
          EdgeInsets.symmetric(
            horizontal: GtSpacing.s2,
            vertical: GtSpacing.s1,
          ),
        ),
      ),
    ),
    child: Text(
      label,
      style: GtText.caption(Color.lerp(colors.textMuted, colors.surface, 0.25)!)
          .copyWith(fontSize: 12, height: 1.25),
    ),
  );

  FItem _option({
    required Key key,
    required String label,
    required bool selected,
    required GtColors colors,
    required VoidCallback onPressed,
    String? icon,
    bool enabled = true,
  }) {
    final color = selected ? colors.actionPrimary : colors.textPrimary;
    return FItem(
      key: key,
      style: const FItemStyleDelta.delta(
        contentStyle: FItemContentStyleDelta.delta(
          suffixedPadding: EdgeInsetsGeometryDelta.value(
            EdgeInsets.symmetric(
              horizontal: GtSpacing.s2,
              vertical: GtSpacing.s2,
            ),
          ),
          unsuffixedPadding: EdgeInsetsGeometryDelta.value(
            EdgeInsets.symmetric(
              horizontal: GtSpacing.s2,
              vertical: GtSpacing.s1,
            ),
          ),
        ),
      ),
      enabled: enabled,
      onPress: onPressed,
      semanticsChecked: selected,
      prefix: icon == null ? null : GtIcon(icon, size: 18, color: color),
      title: Text(
        label,
        style: GtText.body(color).copyWith(fontSize: 15, height: 1.4),
      ),
      suffix: SizedBox(
        width: 18,
        child: selected ? GtIcon(GtIcons.check, size: 18, color: color) : null,
      ),
    );
  }
}
