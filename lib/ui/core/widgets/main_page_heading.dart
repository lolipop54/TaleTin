import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/gt_tokens.dart';
import 'decorations.dart';

/// 统计和设置各自传入文字，共用字号、折角和落款位置。
class MainPageHeading extends StatelessWidget {
  const MainPageHeading({
    super.key,
    required this.title,
    required this.subtitle,
    required this.signature,
    this.columnGap = GtSpacing.s3,
  });

  final String title;
  final String subtitle;
  final (String, String) signature;
  final double columnGap;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final caption = GtText.caption(colors.textSecondary).copyWith(height: 1.7);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FoldCornerHeading(
                title,
                pageTitle: true,
                style: GtText.pageTitle(colors.textPrimary)
                    .copyWith(fontSize: GtSize.mainPageTitle),
              ),
              const SizedBox(height: GtSpacing.s1),
              Text(
                subtitle,
                maxLines: windows ? 1 : null,
                overflow: windows ? TextOverflow.ellipsis : null,
                style: GtText.body(colors.textSecondary)
                    .copyWith(fontSize: 14, letterSpacing: 1),
              ),
            ],
          ),
        ),
        SizedBox(width: columnGap),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(signature.$1, style: caption),
            Text(signature.$2, style: caption),
            const SizedBox(height: GtSpacing.s2),
            Container(width: 18, height: 1, color: colors.borderControl),
          ],
        ),
      ],
    );
  }
}

/// Windows 切换统计、设置或打开设置子页时，页头停在同一位置。
class WindowsMainPageLayout extends StatelessWidget {
  const WindowsMainPageLayout({
    super.key,
    required this.heading,
    required this.child,
  });

  final MainPageHeading heading;
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final edge = constraints.maxWidth >= GtSize.desktopTwoColumnMinWidth
            ? GtSpacing.s8
            : GtSpacing.s4;
        return Padding(
          padding: EdgeInsets.fromLTRB(edge, GtSpacing.s5, edge, 0),
          child: Column(
            children: [
              heading,
              const SizedBox(height: GtSpacing.s4),
              Expanded(child: child),
            ],
          ),
        );
      },
    ),
  );
}
