import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../../../domain/services/reading_statistics_summary.dart';
import '../../../core/theme/app_theme.dart' show GtText;
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/brush_section_title.dart';
import '../view_models/statistics_providers.dart';
import 'statistics_card.dart';

class StatisticsOverview extends StatelessWidget {
  const StatisticsOverview({super.key, required this.summary});

  final ReadingStatisticsSummary summary;

  static const _gap = GtSpacing.s2 + GtSpacing.s0;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final labelStyle = GtText.caption(colors.home.secondary)
        .copyWith(fontSize: 13);
    final valueStyle = TextStyle(
      fontSize: android ? 16 : 18,
      fontWeight: FontWeight.w600,
      height: 1.15,
      color: colors.actionPrimary,
    );
    final cardPadding = EdgeInsets.symmetric(
      horizontal: android ? GtSpacing.s2 : GtSpacing.s3,
      vertical: _gap,
    );

    Widget card(String label, String value) => StatisticsCard(
      key: ValueKey('statistics-overview-$label'),
      padding: cardPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(height: GtSpacing.s1),
          if (value.contains('小时'))
            LayoutBuilder(
              builder: (context, constraints) => _durationText(
                context,
                value,
                valueStyle,
                constraints.maxWidth,
              ),
            )
          else
            Text(value, style: valueStyle),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const BrushSectionTitle('总览', atPageEdge: true),
        const SizedBox(height: GtSpacing.s4),
        Table(
          columnWidths: const {1: FixedColumnWidth(_gap)},
          defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
          children: [
            TableRow(
              children: [
                card('今日', readingDuration(summary.todayMs)),
                const SizedBox.shrink(),
                card('本周', readingDuration(summary.weekMs)),
              ],
            ),
            const TableRow(
              children: [
                SizedBox(height: _gap),
                SizedBox(),
                SizedBox(),
              ],
            ),
            TableRow(
              children: [
                card('累计', readingDuration(summary.totalMs)),
                const SizedBox.shrink(),
                card('连续', '${summary.streak}天'),
              ],
            ),
          ],
        ),
      ],
    );
  }

  Widget _durationText(
    BuildContext context,
    String value,
    TextStyle style,
    double availableWidth,
  ) {
    final effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    final width = TextPainter.computeWidth(
      text: TextSpan(
        text: value,
        style: effectiveStyle.copyWith(
          fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
          letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
          wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
    // 用卡片扣除内边距后的宽度判断。空间更紧时仍允许文字自然折行。
    final display = width > availableWidth
        ? value.replaceFirst('小时', '小时\n')
        : value;
    return Text(display, style: style, semanticsLabel: value, softWrap: true);
  }
}
