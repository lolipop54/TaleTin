import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/gt_button.dart';

/// 两端的书签、想法和全文搜索共用卡片外观、点击范围与鼠标反馈。
class ReaderListCard extends StatelessWidget {
  const ReaderListCard({
    super.key,
    required this.chapter,
    required this.onJump,
    required this.child,
    this.footer,
    this.onLongPress,
    this.menuOpen = false,
  });

  final String chapter;
  final VoidCallback? onJump;
  final Widget child;
  final Widget? footer;
  final VoidCallback? onLongPress;
  final bool menuOpen;

  @override
  Widget build(BuildContext context) {
    final palette = ReadingCardColors.of(context);
    const radius = BorderRadius.all(Radius.circular(13));
    return Container(
      margin: const EdgeInsets.only(bottom: GtSpacing.s3),
      decoration: BoxDecoration(
        color: menuOpen ? palette.activeSurface : palette.surface,
        borderRadius: radius,
        border: Border.all(color: palette.border, width: .65),
        boxShadow: [
          BoxShadow(
            color: palette.shadow,
            blurRadius: 7,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      // 点击区域包含卡片留白，不包含卡片间距。内层按钮各自处理手势。
      // Windows 的手形由 GtButton 提供。换词后暂留的旧结果传 null。
      child: GtButton.raw(
        onPressed: onJump,
        onLongPress: onLongPress,
        borderRadius: radius,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, footer == null ? 16 : 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (chapter.isNotEmpty) ...[
                Text(
                  chapter,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.gtColors.textPrimary,
                    height: 1.45,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 9),
              ],
              child,
              if (footer != null) ...[const SizedBox(height: 10), footer!],
            ],
          ),
        ),
      ),
    );
  }
}
