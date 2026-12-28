import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';

/// 年历的每列是一周。宽屏显示两个半年，窄屏只横向滚动一条全年热图。
class CalendarYearHeatmap extends StatelessWidget {
  const CalendarYearHeatmap({
    super.key,
    required this.year,
    required this.anchor,
    required this.wide,
    required this.dayBuilder,
  });

  final int year;
  final DateTime anchor;
  final bool wide;
  final Widget Function(DateTime) dayBuilder;

  static const _labelSize = 11.0;
  static const _weekdayColumnWidth = 16.0;

  static double _labelScale(TextScaler scaler) =>
      math.max(1.0, scaler.scale(_labelSize) / _labelSize);

  static double preferredWideWidth(TextScaler scaler) {
    final scale = _labelScale(scaler);
    // 半年通常占 27 个周列。常规字号每列预留 21 dp，大字号增加空间。
    // 翻到占 28 列的年份时，现有方格计算会在同一卡片宽度内收小。
    final weekWidth = 21.0 + (scale - 1) * 6;
    return _weekdayColumnWidth * scale + 27 * weekWidth + GtSpacing.s2;
  }

  @override
  Widget build(BuildContext context) {
    final scale = _labelScale(MediaQuery.textScalerOf(context));
    final weekdayWidth = _weekdayColumnWidth * scale;
    final headerHeight = 18.0 * scale;
    final weekdayStyle = GtText.caption(context.gtColors.home.secondary)
        .copyWith(fontSize: _labelSize);
    final first = _weeks(1, wide ? 7 : 13);
    final second = wide ? _weeks(7, 13) : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - weekdayWidth;
        const gap = GtSpacing.s3;
        // 两个半年用同一个边长。多余宽度和高度留白，不拉伸单个日期。
        final side = second == null
            ? 24.0
            : math
                  .min(
                    available / math.max(first.count, second.count),
                    (constraints.maxHeight - headerHeight * 2 - gap) / 14,
                  )
                  .floorToDouble();
        Widget band(_CalendarWeeks weeks, int firstMonth, int endMonth) {
          final (:start, :end, :monday, count: weekCount) = weeks;
          final labels = {
            for (var month = firstMonth; month < endMonth; month++)
              DateTime.utc(year, month).difference(monday).inDays ~/ 7: month,
          };
          Widget week(int index) => SizedBox(
            width: side,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: headerHeight,
                  child: switch (labels[index]) {
                    final month? => OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 0,
                      maxWidth: 38.0 * scale,
                      child: Text('$month月', style: weekdayStyle, maxLines: 1),
                    ),
                    null => null,
                  },
                ),
                for (var weekday = 0; weekday < 7; weekday++)
                  SizedBox(
                    height: side,
                    child: switch (monday.add(
                      Duration(days: index * 7 + weekday),
                    )) {
                      final day
                          when !day.isBefore(start) && day.isBefore(end) =>
                        Padding(
                          padding: const EdgeInsets.all(1),
                          child: dayBuilder(day),
                        ),
                      _ => null,
                    },
                  ),
              ],
            ),
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: weekdayWidth,
                child: Column(
                  children: [
                    SizedBox(height: headerHeight),
                    for (final label in ['一', '', '三', '', '五', '', '日'])
                      SizedBox(
                        height: side,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(label, style: weekdayStyle, maxLines: 1),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: wide
                    ? Row(
                        children: [
                          for (var index = 0; index < weekCount; index++)
                            week(index),
                        ],
                      )
                    : _ScrollableWeeks(
                        key: ValueKey(year),
                        year: year,
                        height: headerHeight + side * 7,
                        columnWidth: side,
                        weekCount: weekCount,
                        firstOffset: anchor.year != year
                            ? 0
                            : ((DateTime.utc(
                                                    year,
                                                    anchor.month,
                                                    anchor.day,
                                                  ).difference(monday).inDays ~/
                                                  7 +
                                              4) *
                                          side -
                                      available)
                                  .clamp(
                                    0.0,
                                    math.max(0.0, weekCount * side - available),
                                  )
                                  .toDouble(),
                        weekBuilder: week,
                      ),
              ),
            ],
          );
        }

        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            band(first, 1, wide ? 7 : 13),
            if (second != null) ...[
              const SizedBox(height: gap),
              band(second, 7, 13),
            ],
          ],
        );
      },
    );
  }

  _CalendarWeeks _weeks(int firstMonth, int endMonth) {
    final start = DateTime.utc(year, firstMonth);
    final end = DateTime.utc(year, endMonth);
    final monday = start.subtract(Duration(days: start.weekday - 1));
    return (
      start: start,
      end: end,
      monday: monday,
      count: (end.difference(monday).inDays + 6) ~/ 7,
    );
  }
}

typedef _CalendarWeeks = ({
  DateTime start,
  DateTime end,
  DateTime monday,
  int count,
});

class _ScrollableWeeks extends StatefulWidget {
  const _ScrollableWeeks({
    super.key,
    required this.year,
    required this.height,
    required this.columnWidth,
    required this.weekCount,
    required this.firstOffset,
    required this.weekBuilder,
  });

  final int year;
  final double height;
  final double columnWidth;
  final int weekCount;
  final double firstOffset;
  final Widget Function(int) weekBuilder;

  @override
  State<_ScrollableWeeks> createState() => _ScrollableWeeksState();
}

class _ScrollableWeeksState extends State<_ScrollableWeeks> {
  late final _controller = ScrollController(
    initialScrollOffset: widget.firstOffset,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return SizedBox(
      height: widget.height,
      child: ScrollConfiguration(
        behavior: behavior.copyWith(
          scrollbars: false,
          dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
        ),
        child: ListView.builder(
          key: PageStorageKey('statistics-year-scroll-${widget.year}'),
          controller: _controller,
          scrollDirection: Axis.horizontal,
          itemExtent: widget.columnWidth,
          itemCount: widget.weekCount,
          itemBuilder: (context, index) => widget.weekBuilder(index),
        ),
      ),
    );
  }
}
