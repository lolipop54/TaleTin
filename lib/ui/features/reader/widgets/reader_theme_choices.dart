import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';
import '../view_models/reader_settings_view_model.dart';
import 'reader_desktop_layout.dart';
import 'reader_option_route.dart';
import 'reader_theme_catalog.dart';
import 'reading_theme_tile.dart';

/// 手机延用原来四块等宽的尺寸横向滑动；桌面按三列排列。
class ReaderThemeChoices extends ConsumerWidget {
  const ReaderThemeChoices({super.key, required this.bookId});
  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(readerSettingsProvider(bookId)).value!;
    if (settings.format?.usesOriginalWebView != true ||
        !settings.layoutMode.isOriginal) {
      return LayoutBuilder(
        builder: (context, box) {
          const gap = GtSpacing.s3;
          final columns = readerUsesDesktopPanels ? 3 : 4;
          final width = (box.maxWidth - (columns - 1) * gap) / columns;
          final cards = [
            for (final theme in [...quickReadingThemes, null])
              SizedBox(
                width: width,
                child: ReadingThemeTile(
                  key: ValueKey('quick-${theme?.name ?? "more"}'),
                  theme: theme,
                  selected: settings.theme.name == theme?.name,
                  onTap: theme == null
                      ? () => showReaderOption<void>(
                          context,
                          ref,
                          (_) => ReaderThemeCatalog(bookId: bookId),
                          bookId: bookId,
                          shrinkWrap: true,
                        )
                      : () => ref
                            .read(readerSettingsProvider(bookId).notifier)
                            .setTheme(theme),
                ),
              ),
          ];
          if (readerUsesDesktopPanels) {
            return Column(
              spacing: gap,
              children: [
                for (var i = 0; i < cards.length; i += columns)
                  Row(spacing: gap, children: cards.sublist(i, i + columns)),
              ],
            );
          }
          return SingleChildScrollView(
            key: const PageStorageKey('reading-theme-strip'),
            scrollDirection: Axis.horizontal,
            child: Row(spacing: gap, children: cards),
          );
        },
      );
    }
    final vm = ref.read(readerSettingsProvider(bookId).notifier);
    final colors = context.gtColors;
    return Row(
      children: [
        for (final theme in ReadingTheme.displayOrder) ...[
          Expanded(
            child: GtButton.raw(
              borderRadius: BorderRadius.circular(GtRadius.control),
              onPressed: () => vm.setTheme(theme),
              child: Column(
                children: [
                  Stack(
                    children: [
                      Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: theme.background,
                          borderRadius: BorderRadius.circular(GtRadius.control),
                          border: Border.all(
                            width: settings.theme.name == theme.name ? 2 : 1,
                            color: settings.theme.name == theme.name
                                ? colors.actionPrimary
                                : colors.borderSubtle,
                          ),
                        ),
                      ),
                      if (settings.theme.name == theme.name)
                        Positioned(
                          bottom: 3,
                          right: 3,
                          child: GtIcon(
                            GtIcons.checkCircle,
                            size: 16,
                            color: colors.actionPrimary,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: GtSpacing.s1),
                  Text(
                    theme == ReadingTheme.paper ? '柔和' : theme.label,
                    style: GtText.caption(colors.textSecondary)
                        .copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          if (theme != ReadingTheme.night) const SizedBox(width: GtSpacing.s3),
        ],
      ],
    );
  }
}
