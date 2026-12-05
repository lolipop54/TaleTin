import 'dart:math' as math;

import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../../../app/router/main_pages_ready.dart';
import '../widgets/achievement_wall.dart';
import '../widgets/achievement_reward_host.dart';
import '../../../../app/di/achievement_providers.dart';
import '../../../../domain/rules/achievement_rules.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../view_models/statistics_providers.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/main_page_heading.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../widgets/calendar_card.dart';
import '../widgets/reading_day_sheet.dart';
import '../widgets/reading_trend_card.dart';
import '../widgets/statistics_card.dart';

/// 阅读统计页：概览、阅读日历、阅读趋势和阅读勋章。
class AchievementsView extends ConsumerWidget {
  const AchievementsView({super.key, this.artPrepared = false});

  /// 主导航已经等徽章就绪；独立页面入口仍自行准备，避免首帧闪加载态。
  final bool artPrepared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    MainPagesReady.dependOn(context);
    final state = ref.watch(statisticsPageProvider);
    final clock = ref.watch(statisticsDateProvider).value ?? DateTime.now();
    final achievements = ref.watch(achievementPageProvider);
    final data = state.value;
    if (data == null || achievements.value == null) {
      return Scaffold(
        body: (state.hasError || achievements.hasError)
            ? GtErrorView(
                title: '阅读统计暂时无法读取',
                onRetry: () {
                  ref.invalidate(statisticsPageProvider);
                  ref.invalidate(achievementPageProvider);
                },
              )
            : const GtLoadingView(label: '正在读取阅读记录…'),
      );
    }
    final page = AchievementRewardHost(
      child: _AchievementsPage(
        data: data,
        // 三个区块都使用同一份快照的日期，跨日准备期间不混用新旧日期。
        now: data.summary(clock).today,
        achievements: achievements.value!,
        error: state.hasError || achievements.hasError,
        retry: () {
          ref.invalidate(statisticsPageProvider);
          ref.read(achievementServiceProvider).refresh();
        },
      ),
    );
    return artPrepared ? page : AchievementArtReady(child: page);
  }
}

class _AchievementsPage extends StatefulWidget {
  const _AchievementsPage({
    required this.data,
    required this.now,
    required this.error,
    required this.retry,
    required this.achievements,
  });
  final AchievementEvaluation achievements;
  final StatisticsPageData data;
  final DateTime now;
  final bool error;
  final VoidCallback retry;

  @override
  State<_AchievementsPage> createState() => _AchievementsPageState();
}

class _AchievementsPageState extends State<_AchievementsPage> {
  static const _maxContentWidth = 1648.0;

  // 换布局时继续使用原来的年份、日期、趋势周期和柱子。
  final _calendarKey = GlobalKey();
  final _trendKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final heading = MainPageHeading(
      title: '统计',
      subtitle: '以阅读，见更大的自己',
      signature: const ('书页之间', '自有远方'),
      columnGap: windows ? GtSpacing.s3 : 0,
    );
    final retryButton = widget.error
        ? GtButton(
            onPressed: widget.retry,
            child: const Text('更新失败，保留上次记录。点击重试'),
          )
        : null;
    final statistics = LayoutBuilder(
      builder: (context, box) =>
          _statisticsLayout(context, colors, box.maxWidth),
    );
    final wall = AchievementWall(data: widget.achievements);
    final body = windows
        ? WindowsMainPageLayout(
            heading: heading,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: GtSpacing.s6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [?retryButton, statistics, wall],
              ),
            ),
          )
        : SafeArea(
            bottom: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                GtSpacing.s5,
                GtSpacing.s5,
                GtSpacing.s5,
                // 页面延伸到底栏后方，末尾留白保证最后一组勋章能滚出底栏。
                GtSpacing.s6 + MediaQuery.paddingOf(context).bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  heading,
                  ?retryButton,
                  const SizedBox(height: GtSpacing.s4),
                  statistics,
                  wall,
                ],
              ),
            ),
          );
    final horizontalPadding = windows ? GtSpacing.s8 : GtSpacing.s5;
    return Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: _maxContentWidth + 2 * horizontalPadding,
          ),
          child: body,
        ),
      ),
    );
  }

  Widget _statisticsLayout(
    BuildContext context,
    GtColors colors,
    double width,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = textScaler.scale(1);
    final wide = switch (defaultTargetPlatform) {
      TargetPlatform.windows =>
        width >= GtSize.desktopTwoColumnMinWidth * textScale,
      TargetPlatform.android =>
        MediaQuery.orientationOf(context) == Orientation.landscape &&
            width >= GtSize.mobileStatisticsTwoColumnMinWidth * textScale,
      _ => false,
    };
    const gap = GtSpacing.s4;
    final data = widget.data;
    final now = widget.now;
    final summary = data.summary(now);
    final overview = _buildOverview(colors, wide);
    final calendar = CalendarCard(
      key: _calendarKey,
      days: data.statistics.days,
      dayIndex: summary.daysByDate,
      today: now,
      wide: wide,
      onDate: (date) => showReadingDay(context, data, now, date),
    );
    final trend = ReadingTrendCard(key: _trendKey, summary: summary, wide: wide);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (wide)
          // 适中的窗口按原比例分栏。宽度有余时，年历按方格所需宽度收住，
          // 左栏拿到剩余空间，并继续决定两张卡片的共同底边。
          Table(
            columnWidths: {
              1: const FixedColumnWidth(gap),
              2: FixedColumnWidth(
                math.min(
                  (width - gap) * .59,
                  CalendarCard.preferredWideWidth(textScaler),
                ),
              ),
            },
            children: [
              TableRow(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      overview,
                      const SizedBox(height: GtSpacing.s8),
                      trend,
                    ],
                  ),
                  const SizedBox.shrink(),
                  TableCell(
                    verticalAlignment: TableCellVerticalAlignment.fill,
                    child: calendar,
                  ),
                ],
              ),
            ],
          )
        else ...[
          overview,
          const SizedBox(height: gap),
          calendar,
          const SizedBox(height: gap),
          trend,
        ],
        const SizedBox(height: GtSpacing.s5),
        Divider(height: 1, color: colors.borderSubtle),
        const SizedBox(height: GtSpacing.s4),
      ],
    );
  }

  Widget _buildOverview(GtColors colors, bool twoRows) {
    final s = widget.data.overviewSummary(widget.now);
    final items = [
      ('今日', readingDuration(s.todayMs)),
      ('本周', readingDuration(s.weekMs)),
      ('累计', readingDuration(s.totalMs)),
      ('连续', '${s.streak}天'),
    ];
    Widget row(int first, int end) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = first; index < end; index++) ...[
          if (index > first)
            Container(
              width: 1,
              height: 40,
              margin: const EdgeInsets.symmetric(horizontal: GtSpacing.s2),
              color: colors.borderSubtle,
            ),
          Expanded(child: _metric(colors, items[index].$1, items[index].$2)),
        ],
      ],
    );
    return Column(
      key: const ValueKey('statistics-overview'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatisticsSectionTitle('总览'),
        const SizedBox(height: GtSpacing.s4),
        if (twoRows) ...[
          row(0, 2),
          const SizedBox(height: GtSpacing.s8),
          row(2, 4),
        ] else
          row(0, 4),
      ],
    );
  }

  Widget _metric(GtColors colors, String label, String value) => Column(
    key: ValueKey('statistics-overview-$label'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: GtText.caption(colors.textSecondary).copyWith(fontSize: 13),
      ),
      const SizedBox(height: GtSpacing.s1),
      FittedBox(
        alignment: Alignment.centerLeft,
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            height: 1.15,
            color: colors.actionPrimary,
          ),
        ),
      ),
    ],
  );
}
