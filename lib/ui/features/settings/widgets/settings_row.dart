import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/gt_icon.dart';

/// 名称靠左、值或开关靠右；普通字号统一 48dp，大字号允许自然增高。
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.label,
    this.value,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.divider = true,
    this.mainPage = false,
    this.scaleValueDown = false,
  });

  final String label;
  final String? value;
  final String? subtitle;
  final Widget? trailing;

  final VoidCallback? onTap;
  final bool divider;
  final bool mainPage;

  /// 格式清单优先使用标签以外的宽度，放不下时只缩小右侧文字。
  final bool scaleValueDown;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final ink = mainPage ? colors.home.title : colors.textPrimary;
    final secondary = mainPage ? colors.home.secondary : colors.textSecondary;
    final line = mainPage ? colors.home.divider : colors.borderSubtle;
    final title = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: GtText.body(ink).copyWith(fontSize: 14)),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(subtitle!, style: GtText.caption(secondary)),
        ],
      ],
    );
    final valueText = value == null || trailing != null
        ? null
        : Text(
            value!,
            textAlign: TextAlign.right,
            maxLines: 1,
            softWrap: scaleValueDown ? false : null,
            overflow: scaleValueDown
                ? TextOverflow.clip
                : TextOverflow.ellipsis,
            style: GtText.caption(secondary).copyWith(fontSize: 12),
          );
    final row = Container(
      constraints: const BoxConstraints(minHeight: 48),
      decoration: divider
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: line)),
            )
          : null,
      child: Row(
        children: [
          if (scaleValueDown) title else Expanded(child: title),
          const SizedBox(width: GtSpacing.s3),
          if (trailing != null)
            trailing!
          else ...[
            if (valueText != null)
              Expanded(
                child: scaleValueDown
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: valueText,
                      )
                    : valueText,
              ),
            const SizedBox(width: GtSpacing.s1),
            if (onTap != null)
              GtIcon(GtIcons.chevronRight, size: 20, color: colors.textMuted),
          ],
        ],
      ),
    );
    // 只有整行可点击时才给行加按钮，避免子控件获焦时整行也画焦点框。
    return onTap == null ? row : GtButton.raw(onPressed: onTap, child: row);
  }
}
