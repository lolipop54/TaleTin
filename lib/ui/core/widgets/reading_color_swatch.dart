import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';
import 'gt_icon.dart';

/// 阅读背景、主题和自定义色值都使用同一套圆角、前景边框与勾选位置。
class ReadingColorSwatch extends StatelessWidget {
  const ReadingColorSwatch({
    super.key,
    required this.background,
    required this.child,
    this.selected = false,
    this.height = 44,
  });
  final Color background;
  final Widget child;
  final bool selected;
  final double height;
  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(GtRadius.control),
      ),
      // 图片先按外轮廓裁切，边框最后绘制，避免方形缩略图盖住圆角。
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(GtRadius.control),
        border: Border.all(
          color: selected ? colors.actionPrimary : colors.borderSubtle,
          width: selected ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (selected)
            Positioned(
              right: 3,
              bottom: 3,
              child: GtIcon(
                GtIcons.checkCircle,
                size: 16,
                color: colors.actionPrimary,
              ),
            ),
        ],
      ),
    );
  }
}
