import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/reading_color_swatch.dart';
import '../../../core/widgets/gt_button.dart';

class ReadingThemeTile extends StatelessWidget {
  const ReadingThemeTile({
    super.key,
    this.theme,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });
  final ReadingTheme? theme;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return Semantics(
      selected: selected,
      child: GtButton.raw(
        onPressed: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(GtRadius.control),
        child: ReadingColorSwatch(
          background: theme?.background ?? colors.surface,
          selected: selected,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Text(
                theme?.label ?? '更多',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GtText.body(theme?.primary ?? colors.textPrimary)
                    .copyWith(fontSize: theme == null ? 14 : 13),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
