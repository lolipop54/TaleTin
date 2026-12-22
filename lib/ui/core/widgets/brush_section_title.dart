import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';

/// 统计和设置共用的分区标题，笔刷随文字宽度伸缩，不参与标题排版。
class BrushSectionTitle extends StatelessWidget {
  const BrushSectionTitle(this.title, {super.key, this.atPageEdge = false});

  static const stroke = AssetImage('assets/pics/section_brush.png');

  final String title;
  final bool atPageEdge;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = colors.actionPrimary;
    // Windows 统计页的滚动区紧贴左栏，向外延伸会裁掉起笔。
    final flushLeft =
        atPageEdge && defaultTargetPlatform == TargetPlatform.windows;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: flushLeft ? 0 : -3.5,
          right: -12,
          bottom: -2,
          height: title.length > 2 ? 16 : 15,
          child: ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (rect) => LinearGradient(
              colors: [
                ink.withValues(alpha: dark ? .515 : .26),
                ink.withValues(alpha: dark ? .345 : .16),
              ],
            ).createShader(rect),
            // 斜向飞白已合入透明纹理，保留收锋，并透出实际的页面或卡片底色。
            child: const Image(
              image: stroke,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium,
              excludeFromSemantics: true,
            ),
          ),
        ),
        Text(
          title,
          style: TextStyle(
            fontSize: 17,
            height: 1.35,
            fontWeight: FontWeight.w700,
            color: colors.textPrimary,
          ),
        ),
      ],
    );
  }
}
