import 'package:flutter/material.dart';

import '../../../../domain/models/reading_statistics.dart';
import '../../../../domain/services/reading_segment_slicer.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';
import '../view_models/statistics_providers.dart';
import 'calendar_year_heatmap.dart';
import 'statistics_card.dart';

class CalendarCard extends StatefulWidget {
  const CalendarCard({
    super.key,
    required this.days,
    required this.today,
    this.wide = false,
    this.dayIndex,
    this.onDate,
  });

  final List<DailyReadingStats> days;
  final DateTime today;
  final bool wide;
  final Map<String, DailyReadingStats>? dayIndex;
  final Future<void> Function(String)? onDate;

  static double preferredWideWidth(TextScaler textScaler) =>
      CalendarYearHeatmap.preferredWideWidth(textScaler) + 2 * GtSpacing.s4;

  @override
  State<CalendarCard> createState() => _CalendarCardState();
}

class _CalendarCardState extends State<CalendarCard> {
  static const _heatOpacity = [.12, .25, .4, .6];

  late int _year = widget.today.year;
  late String _selected = readingDate(widget.today);
  late Map<String, DailyReadingStats> _daysByDate = _indexDays();
  bool _opening = false;

  Map<String, DailyReadingStats> _indexDays() {
    if (widget.dayIndex case final index?) return index;
    final index = <String, DailyReadingStats>{};
    for (final day in widget.days) {
      index.putIfAbsent(day.date, () => day);
    }
    return index;
  }

  @override
  void didUpdateWidget(covariant CalendarCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.days, widget.days) ||
        !identical(oldWidget.dayIndex, widget.dayIndex)) {
      _daysByDate = _indexDays();
    }
  }

  static int _heatLevel(int minutes) {
    if (minutes <= 0) return 0;
    if (minutes < 15) return 1;
    if (minutes < 30) return 2;
    if (minutes < 60) return 3;
    return 4;
  }

  Future<void> _open(String date) async {
    if (_opening) return;
    setState(() => _selected = date);
    _opening = true;
    try {
      await widget.onDate?.call(date);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final surface = StatisticsCard.backgroundOf(context);
    // 日期方格和图例使用同一组颜色，透明度以日历卡片的实际底色为基准。
    final heatColors = [
      Color.alphaBlend(colors.subtle.withValues(alpha: .68), surface),
      for (final opacity in _heatOpacity)
        Color.alphaBlend(
          colors.actionPrimary.withValues(alpha: opacity),
          surface,
        ),
    ];
    final selected = DateTime.parse(_selected);
    final heatmap = CalendarYearHeatmap(
      year: _year,
      anchor: selected.year == _year ? selected : widget.today,
      wide: widget.wide,
      dayBuilder: (day) => _dayCell(day, colors, heatColors),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final fill = widget.wide && constraints.hasBoundedHeight;
        final card = StatisticsCard(
          key: const ValueKey('reading-calendar'),
          child: Column(
            mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _arrow(colors, -1),
                  Expanded(
                    child: Text(
                      '$_year年',
                      textAlign: TextAlign.center,
                      style: GtText.sectionTitle(colors.textPrimary)
                          .copyWith(fontSize: 16),
                    ),
                  ),
                  _arrow(colors, 1),
                ],
              ),
              const SizedBox(height: GtSpacing.s2),
              if (fill) Expanded(child: heatmap) else heatmap,
              const SizedBox(height: GtSpacing.s2),
              _legend(colors, heatColors),
            ],
          ),
        );
        return Column(
          mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const StatisticsSectionTitle('阅读日历'),
            const SizedBox(height: GtSpacing.s3),
            if (fill) Expanded(child: card) else card,
          ],
        );
      },
    );
  }

  Widget _arrow(GtColors colors, int direction) {
    final previous = direction < 0;
    return SizedBox.square(
      dimension: 42,
      child: GtButton.raw(
        key: ValueKey(
          previous
              ? 'statistics-calendar-previous'
              : 'statistics-calendar-next',
        ),
        tooltip: previous ? '上一年' : '下一年',
        onPressed: () => setState(() => _year += direction),
        borderRadius: BorderRadius.circular(9),
        child: Center(
          child: GtIcon(
            previous ? GtIcons.chevronLeft : GtIcons.chevronRight,
            size: 18,
            color: colors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _dayCell(DateTime day, GtColors colors, List<Color> heatColors) {
    final date = readingDate(day);
    final duration = _daysByDate[date]?.totalMs ?? 0;
    final isToday = date == readingDate(widget.today);
    final selected = _selected == date;
    final radius = BorderRadius.circular(3);
    return Semantics(
      label:
          '${day.year}年${day.month}月${day.day}日${isToday ? '，今天' : ''}，${readingDuration(duration)}',
      selected: selected,
      child: GtButton.raw(
        key: ValueKey('statistics-date-$date'),
        onPressed: () => _open(date),
        borderRadius: radius,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: heatColors[_heatLevel(duration ~/ 60000)],
            borderRadius: radius,
            border: selected ? Border.all(color: colors.actionPrimary) : null,
          ),
        ),
      ),
    );
  }

  Widget _legend(GtColors colors, List<Color> heatColors) => Wrap(
    spacing: GtSpacing.s2,
    runSpacing: GtSpacing.s1,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        '分钟',
        style: GtText.caption(colors.textSecondary).copyWith(fontSize: 11),
      ),
      for (final (index, label) in [
        '0',
        '1-14',
        '15-29',
        '30-59',
        '60+',
      ].indexed)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: heatColors[index],
                borderRadius: BorderRadius.circular(3),
                border: index == 0
                    ? Border.all(color: colors.borderSubtle)
                    : null,
              ),
            ),
            const SizedBox(width: 3),
            Text(
              label,
              style: GtText.caption(colors.textSecondary)
                  .copyWith(fontSize: 11),
            ),
          ],
        ),
    ],
  );
}
