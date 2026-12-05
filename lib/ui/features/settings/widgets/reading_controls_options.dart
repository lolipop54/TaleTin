import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../domain/repositories/reading_controls_repository.dart';

import '../../../../app/di/reading_controls_providers.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_switch.dart';
import '../view_models/settings_view_model.dart';
import 'settings_action.dart';
import 'reading_choice_select.dart';
import 'settings_row.dart';
import 'turn_duration_picker.dart';

/// 打开子页前一起读好开关，避免先显示默认值再跳到保存值。
final readingControlsReadyProvider = FutureProvider<void>((ref) async {
  await Future.wait([
    ref.watch(readingControlsProvider.future),
    ref.watch(statusInfoVisibleProvider.future),
  ]);
});

/// 设置页与阅读面板共用全局开关；阅读面板的常亮入口放在亮度面板。
class ReadingControlsOptions extends ConsumerWidget {
  const ReadingControlsOptions({
    super.key,
    this.includeKeepAwake = true,
    this.includePdfFixedViewMode = true,
    this.includeTurnDuration = true,
    this.includeLeftTapNextPage = true,
    this.includeEdgeContents = true,
    this.onOpenShortcuts,
  });

  final bool includeKeepAwake;
  final bool includePdfFixedViewMode;
  final bool includeTurnDuration;
  final bool includeLeftTapNextPage;
  final bool includeEdgeContents;
  final VoidCallback? onOpenShortcuts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controls = ref.watch(readingControlsProvider).value;
    final status = ref.watch(statusInfoVisibleProvider).value;
    if (controls == null || status == null) return const SizedBox.shrink();
    final vm = ref.read(readingControlsProvider.notifier);
    final mobileControls = defaultTargetPlatform != TargetPlatform.windows;
    Widget option(
      String label,
      bool value,
      Future<void> Function(bool) save, {
      String? subtitle,
    }) => SettingsRow(
      divider: false,
      label: label,
      subtitle: subtitle,
      trailing: GtSwitch(
        value: value,
        onChanged: (next) => saveSetting(context, () => save(next)),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsRow(
          divider: false,
          label: '阅读进度样式',
          trailing: ReadingChoiceSelect(
            value: controls.progressStyle,
            options: ReadingProgressStyle.values,
            label: (style) => switch (style) {
              ReadingProgressStyle.percentage => '百分比',
              ReadingProgressStyle.pages => '页码',
            },
            onChanged: (value) =>
                saveSetting(context, () => vm.change(progressStyle: value)),
          ),
        ),
        if (includeTurnDuration)
          SettingsRow(
            divider: false,
            label: '翻页动画时长',
            trailing: TurnDurationPicker(
              value: controls.pageTurnDurationMs,
              onChanged: (value) => saveSetting(
                context,
                () => vm.change(pageTurnDurationMs: value),
              ),
            ),
          ),
        if (defaultTargetPlatform == TargetPlatform.android &&
            includeLeftTapNextPage)
          option(
            '点击左侧翻下一页',
            controls.leftTapNextPage,
            (value) => vm.change(leftTapNextPage: value),
          ),
        option(
          '显示状态信息',
          status,
          (_) => ref.read(statusInfoVisibleProvider.notifier).toggle(),
        ),
        if (mobileControls) ...[
          option(
            '显示系统顶部状态栏',
            controls.statusBar,
            (value) => vm.change(statusBar: value),
          ),
          option(
            '显示系统底部导航栏',
            controls.navigationBar,
            (value) => vm.change(navigationBar: value),
          ),
          if (includeKeepAwake)
            option(
              '阅读时屏幕常亮',
              controls.keepAwake,
              (value) => vm.change(awake: value),
            ),
          option(
            '音量键翻页',
            controls.volumeKeys,
            (value) => vm.change(keys: value),
          ),
        ],
        if (includePdfFixedViewMode)
          option(
            '固定视图模式',
            controls.pdfFixedViewMode,
            (value) => vm.change(pdfFixedViewMode: value),
          ),
        if (mobileControls)
          option(
            '底部上滑退出',
            controls.swipeUpToExit,
            (value) => vm.change(swipeUpToExit: value),
            subtitle: '滚动模式为左滑退出',
          ),
        if (!mobileControls && includeEdgeContents)
          option(
            '左侧边缘显示目录',
            controls.desktopEdgeContents,
            (value) => vm.change(desktopEdgeContents: value),
            subtitle: '鼠标滑到左侧边缘弹出目录',
          ),
        if (!mobileControls && onOpenShortcuts != null)
          SettingsRow(
            divider: false,
            label: '快捷键',
            trailing: GtButton.outlined(
              onPressed: onOpenShortcuts,
              style: GtButton.compactStyle.copyWith(
                minimumSize: const WidgetStatePropertyAll(Size(44, 26)),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                ),
                tapTargetSize: MaterialTapTargetSize.padded,
                // 与同一面板的「阅读进度样式」下拉框共用主题边框色。
                side: WidgetStatePropertyAll(
                  BorderSide(color: context.gtColors.borderSubtle),
                ),
                foregroundColor: WidgetStatePropertyAll(
                  context.gtColors.textPrimary,
                ),
                textStyle: const WidgetStatePropertyAll(
                  TextStyle(fontSize: 12),
                ),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              child: const Text('设置'),
            ),
          ),
      ],
    );
  }
}
