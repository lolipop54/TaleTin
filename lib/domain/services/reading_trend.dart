import 'reading_segment_slicer.dart';
import 'reading_statistics_summary.dart';

enum ReadingTrendPeriod { week, month, year }

typedef ReadingTrendBucket = ({DateTime date, int durationMs});

/// 分桶日期用 UTC 表示本地日历上的年月日，加一天不会受夏令时影响。
List<ReadingTrendBucket> readingTrend(
  ReadingStatisticsSummary summary,
  ReadingTrendPeriod period,
) {
  final today = summary.today;
  int durationOn(DateTime day) => day.isAfter(today)
      ? 0
      : summary.daysByDate[readingDate(day)]?.totalMs ?? 0;
  ReadingTrendBucket daily(DateTime day) =>
      (date: day, durationMs: durationOn(day));
  int monthDuration(int month) {
    final last = month == today.month
        ? today.day
        : DateTime.utc(today.year, month + 1, 0).day;
    var total = 0;
    for (var day = 1; day <= last; day++) {
      total += durationOn(DateTime.utc(today.year, month, day));
    }
    return total;
  }

  switch (period) {
    case ReadingTrendPeriod.week:
      final monday = today.subtract(Duration(days: today.weekday - 1));
      return [
        for (var index = 0; index < 7; index++)
          daily(monday.add(Duration(days: index))),
      ];
    case ReadingTrendPeriod.month:
      final last = DateTime.utc(today.year, today.month + 1, 0).day;
      return [
        for (var day = 1; day <= last; day++)
          daily(DateTime.utc(today.year, today.month, day)),
      ];
    case ReadingTrendPeriod.year:
      return [
        for (var month = 1; month <= 12; month++)
          (
            date: DateTime.utc(today.year, month),
            durationMs: month > today.month ? 0 : monthDuration(month),
          ),
      ];
  }
}
