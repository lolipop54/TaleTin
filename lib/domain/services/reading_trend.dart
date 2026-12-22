import 'reading_segment_slicer.dart';
import 'reading_statistics_summary.dart';

enum ReadingTrendPeriod {
  week(7),
  month(30),
  year(12);

  const ReadingTrendPeriod(this.count);
  final int count;
}

typedef ReadingTrendBucket = ({DateTime date, int durationMs});

/// 周、月以今天为最后一天，年以本月为最后一个月。
/// summary.today 已用 UTC 表示本地日历日期，跨夏令时也能逐日回退。
List<ReadingTrendBucket> readingTrend(
  ReadingStatisticsSummary summary,
  ReadingTrendPeriod period,
) {
  final today = summary.today;
  final days = summary.daysByDate;
  int durationOn(DateTime day) => days[readingDate(day)]?.totalMs ?? 0;

  return List.generate(period.count, (index) {
    final offset = index + 1 - period.count;
    if (period != ReadingTrendPeriod.year) {
      final date = DateTime.utc(today.year, today.month, today.day + offset);
      return (date: date, durationMs: durationOn(date));
    }

    // 从每月 1 日定位，避免在 31 日往前推一个月时跳过短月。
    final month = DateTime.utc(today.year, today.month + offset);
    final lastDay = offset == 0
        ? today.day
        : DateTime.utc(month.year, month.month + 1, 0).day;
    var total = 0;
    for (var day = 1; day <= lastDay; day++) {
      total += durationOn(DateTime.utc(month.year, month.month, day));
    }
    return (date: month, durationMs: total);
  }, growable: false);
}
