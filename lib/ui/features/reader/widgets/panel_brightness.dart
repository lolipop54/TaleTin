import 'package:taletin/ui/core/widgets/gt_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../../app/di/app_providers.dart';
import '../../../../app/di/reading_controls_providers.dart';
import '../../settings/widgets/settings_action.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/reader_view_model.dart';
import 'reader_sheet.dart';
import 'reader_desktop_layout.dart';
import 'reader_theme_choices.dart';
import '../../settings/widgets/reading_background_choices.dart';
import '../view_models/pdf_book_provider.dart';
import '../../settings/widgets/settings_slider.dart';

/// 亮度面板（参考图 03-2）。
/// 带百分比的应用窗口亮度滑块，右侧为「随系统」开关。
///
/// 亮度、主题和背景全局保存；跟随系统时保留上一次自定义值，
/// 拖动滑块就保存全局亮度并立刻作用到窗口；离开阅读页窗口恢复原亮度（S14）。
class PanelBrightness extends ConsumerWidget {
  const PanelBrightness({
    super.key,
    required this.bookId,
    this.onBackgroundImportingChanged,
  });

  final String bookId;
  final ValueChanged<bool>? onBackgroundImportingChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(readerSettingsProvider(bookId)).value;
    final controls = ref.watch(readingControlsProvider).value;
    if (settings == null || controls == null) return const SizedBox.shrink();
    final colors = context.gtColors;
    final brightness = settings.brightness;
    final followSystem = brightness == null;
    // 首次未自定义时才取系统值，切换跟随模式不改变滑块位置。
    final systemBrightness = ref.watch(systemBrightnessProvider).value;
    final shown =
        settings.customBrightness ?? brightness ?? systemBrightness ?? 0.5;
    final vm = ref.read(readerSettingsProvider(bookId).notifier);

    return ReaderSheet(
      title: readerUsesDesktopPanels ? '外观' : '亮度',
      onClose: () => ref.read(readerProvider.notifier).closePanel(),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: GtSpacing.s5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: GtSpacing.s2),
            if (!readerUsesDesktopPanels) ...[
              Row(
                children: [
                  Expanded(
                    child: Text('屏幕常亮', style: GtText.body(colors.textPrimary)),
                  ),
                  GtSwitch(
                    value: controls.keepAwake,
                    onChanged: (value) => saveSetting(
                      context,
                      () => ref
                          .read(readingControlsProvider.notifier)
                          .change(awake: value),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: GtSpacing.s3),
              Row(
                children: [
                  Expanded(
                    child: SettingsSlider(
                      trackThickness: GtSliderSize.trackThicknessLarge,
                      thumbRadius: GtSliderSize.thumbRadiusLarge,
                      compact: true,
                      backgroundColor: ReaderSheet.backgroundOf(context),
                      label: '',
                      value: shown,
                      min: 0,
                      max: 1,
                      divisions: 100,
                      format: (v) => '${(v * 100).round()}%',
                      save: vm.setBrightness,
                      onPreview: ref
                          .read(brightnessPreviewProvider(bookId).notifier)
                          .set,
                      leading: Image.asset(
                        'assets/icons_used/亮度-.webp',
                        width: 24,
                        height: 24,
                        color: colors.textSecondary,
                      ),
                      trailing: Image.asset(
                        'assets/icons_used/亮度+.webp',
                        width: 24,
                        height: 24,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: GtSpacing.s3),
                  MergeSemantics(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '随系统',
                          style: GtText.body(colors.textPrimary)
                              .copyWith(fontSize: 13),
                        ),
                        // 只缩小开关外观，保留完整的触摸范围。
                        GtSwitch(
                          scale: 0.65,
                          value: followSystem,
                          onChanged: (follow) =>
                              vm.setBrightness(follow ? null : shown),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: GtSpacing.s4),
              Container(height: 1, color: colors.borderSubtle),
              const SizedBox(height: GtSpacing.s3),
            ],
            Text(
              '阅读主题',
              style: GtText.body(colors.textSecondary).copyWith(fontSize: 14),
            ),
            const SizedBox(height: GtSpacing.s3),
            ReaderThemeChoices(bookId: bookId),
            if (!ref.watch(pdfModeProvider(bookId))) ...[
              const SizedBox(height: GtSpacing.s3),
              Text(
                '阅读背景',
                style: GtText.body(colors.textSecondary).copyWith(fontSize: 14),
              ),
              const SizedBox(height: GtSpacing.s3),
              ReadingBackgroundChoices(
                bookId: bookId,
                onImportingChanged: onBackgroundImportingChanged,
              ),
            ],
            const SizedBox(height: GtSpacing.s4),
          ],
        ),
      ),
    );
  }
}
