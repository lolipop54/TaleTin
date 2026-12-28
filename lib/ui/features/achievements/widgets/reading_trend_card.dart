import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:forui/forui.dart';

import '../../../../domain/services/reading_statistics_summary.dart';
import '../../../../domain/services/reading_trend.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/brush_section_title.dart';
import '../../../core/widgets/gt_button.dart';
import '../view_models/statistics_providers.dart';
import 'statistics_card.dart';

class ReadingTrendCard extends StatefulWidget {
  const ReadingTrendCard({super.key, required this.summary, this.wide = false});

  final ReadingStatisticsSummary summary;
  final bool wide;

  @override
  State<ReadingTrendCard> createState() => _ReadingTrendCardState();
}

class _ReadingTrendCardState extends State<ReadingTrendCard>
    with SingleTickerProviderStateMixin {
  late final _landing = AnimationController(
    vsync: this,
    duration: GtMotion.tabSlide,
    value: 1,
  );
  double _direction = 1;

  @override
  void dispose() {
    _landing.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _landing.value = 1;
  }

  var _period = ReadingTrendPeriod.week;
  late List<ReadingTrendBucket> _buckets = readingTrend(
    widget.summary,
    _period,
  );

  @override
  void didUpdateWidget(covariant ReadingTrendCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.summary != widget.summary) {
      _buckets = readingTrend(widget.summary, _period);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final surface = StatisticsCard.backgroundOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const BrushSectionTitle('阅读趋势', atPageEdge: true),
        const SizedBox(height: GtSpacing.s3),
        StatisticsCard(
          key: const ValueKey('reading-trend'),
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 标签中心位于卡宽的 15%、50%、85%，两端多出的底色由卡片裁齐。
              FractionallySizedBox(
                key: const ValueKey('reading-trend-tabs'),
                widthFactor: 1.05,
                child: _periodTabs(colors, surface, dark),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  GtSpacing.s4,
                  widget.wide ? 20 : 16,
                  GtSpacing.s4,
                  widget.wide ? 22 : 16,
                ),
                child: _TrendChart(
                  key: ValueKey(_period),
                  period: _period,
                  buckets: _buckets,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _periodTabs(GtColors colors, Color surface, bool dark) => FTabs(
    control: FTabControl.lifted(
      index: _period.index,
      // 指示面和柱状图同帧换到目标周期，只有选中面的边缘回弹。
      motion: const FTabMotion(duration: Duration.zero),
      onChange: (index) {
        final period = ReadingTrendPeriod.values[index];
        if (period == _period) return;
        _direction = index > _period.index ? 1 : -1;
        if (!MediaQuery.disableAnimationsOf(context)) _landing.forward(from: 0);
        setState(() {
          _period = period;
          _buckets = readingTrend(widget.summary, period);
        });
      },
    ),
    mouseCursor: SystemMouseCursors.click,
    style: FTabsStyle(
      focusedOutlineStyle: context.theme.tabsStyle.focusedOutlineStyle,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.lerp(surface, colors.textMuted, dark ? .06 : .026)!,
            Color.lerp(surface, colors.textMuted, dark ? .12 : .05)!,
            surface,
          ],
          stops: const [0, .95, 1],
        ),
      ),
      indicatorDecoration: _TrendTabIndicator(surface, _landing, _direction),
      labelTextStyle: FVariants.from(
        GtText.caption(
          colors.textMuted,
          family: context.theme.typography.body.fontFamily,
        ).copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          fontFamilyFallback: const ['sans-serif'],
        ),
        variants: {
          [.selected]: .delta(
            color: colors.home.title,
            fontWeight: FontWeight.w700,
          ),
        },
      ),
      minHeight: 42,
      padding: EdgeInsets.zero,
      spacing: 0,
    ),
    children: [
      for (final (index, label) in const ['周趋势', '月趋势', '年趋势'].indexed)
        FTabEntry(
          label: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              key: ValueKey('statistics-trend-tab-$index'),
              maxLines: 1,
            ),
          ),
          child: const SizedBox.shrink(),
        ),
    ],
  );
}

/// 选中项上窄下宽，底边与当前周期的图表相接。
class _TrendTabIndicator extends Decoration {
  const _TrendTabIndicator(this.color, this.motion, this.direction);

  final Color color;
  final Animation<double> motion;
  final double direction;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _TrendTabPainter(color, motion, direction, onChanged);
}

class _TrendTabPainter extends BoxPainter {
  _TrendTabPainter(
    Color color,
    this.motion,
    this.direction,
    VoidCallback? changed,
  ) : _paint = Paint()..color = color,
      super(changed) {
    if (changed != null) motion.addListener(changed);
  }

  final Animation<double> motion;
  final double direction;

  @override
  void dispose() {
    if (onChanged != null) motion.removeListener(onChanged!);
    super.dispose();
  }

  final Paint _paint;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & configuration.size!;
    final h = rect.height;
    final bend = math.min(h * .14, rect.width * .1);
    final u = motion.value;
    final wave = u == 1 ? 0.0 : math.sin(math.pi * u);
    final lag = direction * wave * math.cos(u * math.pi) * rect.width * .26;
    final l = rect.left, r = rect.right;
    final t = rect.top, b = rect.bottom;
    // 上端从水平边缘圆滑转向斜边，下端向外收平，和图表背景接为一体。
    final path = Path()
      ..moveTo(l + bend, t)
      ..cubicTo(
        l + rect.width * .32 + lag,
        t + wave * (3.6 + 2.6 * direction),
        r - rect.width * .32 + lag,
        t + wave * (3.6 - 2.6 * direction),
        r - bend,
        t,
      )
      ..cubicTo(r, t, r + bend * .6, t + h * .08, r + bend, t + h * .26)
      ..lineTo(r + bend * 1.9, t + h * .83)
      ..cubicTo(r + bend * 2.2, b, r + bend * 2.6, b, r + bend * 3.2, b)
      ..lineTo(l - bend * 3.2, b)
      ..cubicTo(
        l - bend * 2.6,
        b,
        l - bend * 2.2,
        b,
        l - bend * 1.9,
        t + h * .83,
      )
      ..lineTo(l - bend, t + h * .26)
      ..cubicTo(l - bend * .6, t + h * .08, l, t, l + bend, t)
      ..close();
    canvas.drawPath(path, _paint);
  }
}

String _dayLabel(DateTime date) => '${date.month}月${date.day}日';

String _tooltipDuration(int milliseconds) {
  final seconds = milliseconds ~/ 1000;
  if (seconds >= 3600) return '${seconds ~/ 3600}时${seconds ~/ 60 % 60}分';
  if (seconds >= 60) return '${seconds ~/ 60}分${seconds % 60}秒';
  return '$seconds秒';
}

class _TrendChart extends StatefulWidget {
  const _TrendChart({super.key, required this.period, required this.buckets});

  final ReadingTrendPeriod period;
  final List<ReadingTrendBucket> buckets;

  @override
  State<_TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<_TrendChart> {
  static const _plotHeight = 108.0;
  static const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  int? _pressedIndex;

  @override
  void didUpdateWidget(covariant _TrendChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.buckets.first.date != widget.buckets.first.date) {
      _pressedIndex = null;
    }
  }

  void _select(int index) {
    if (_pressedIndex == index) return;
    setState(() => _pressedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final buckets = widget.buckets;
    final peak = buckets.fold(
      0,
      (max, bucket) => math.max(max, bucket.durationMs),
    );
    final total = buckets.fold(0, (sum, bucket) => sum + bucket.durationMs);
    final selected = _pressedIndex;
    final (unit, divisor) = switch (peak) {
      > 0 && < 60000 => ('秒', 1000),
      >= 3600000 when widget.period == ReadingTrendPeriod.year => (
        '小时',
        3600000,
      ),
      _ => ('分钟', 60000),
    };
    final desiredStep = math.max(1.0, peak / divisor / 3);
    var magnitude = 1;
    while (magnitude * 10 < desiredStep) {
      magnitude *= 10;
    }
    final step =
        magnitude *
        [1, 2, 5, 10].firstWhere((n) => n * magnitude >= desiredStep);
    final ceiling = step * 3 * divisor;
    final labelStyle = GtText.caption(colors.home.secondary)
        .copyWith(fontSize: 11);
    final tooltipRoom = MediaQuery.textScalerOf(context).scale(12) + 16;
    final axisWidth =
        MediaQuery.textScalerOf(context).scale(11) *
        (.62 * (step * 3).toString().length + .7);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(unit, style: labelStyle),
            const SizedBox(width: GtSpacing.s2),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  '累计 ${readingDuration(total)}',
                  style: GtText.caption(colors.home.title)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final plotWidth = math.max(1.0, constraints.maxWidth - axisWidth);
            final columnWidth = plotWidth / buckets.length;
            return SizedBox(
              height: tooltipRoom + _plotHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (var row = 0; row < 4; row++) ...[
                    Positioned(
                      left: axisWidth,
                      right: 0,
                      top: tooltipRoom + _plotHeight * row / 3,
                      child: ColoredBox(
                        color: colors.home.divider,
                        child: const SizedBox(height: 1),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      width: axisWidth,
                      top: tooltipRoom + _plotHeight * row / 3,
                      child: FractionalTranslation(
                        translation: const Offset(0, -.5),
                        child: Text('${step * (3 - row)}', style: labelStyle),
                      ),
                    ),
                  ],
                  Positioned(
                    top: tooltipRoom,
                    bottom: 0,
                    left: axisWidth,
                    right: 0,
                    child: TapRegion(
                      // 柱子的点击区共用一个区域，点到外部时仍让原控件响应。
                      enabled: selected != null,
                      onTapOutside: (event) {
                        if (event.buttons == kPrimaryButton) {
                          setState(() => _pressedIndex = null);
                        }
                      },
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (index, bucket) in buckets.indexed)
                            Expanded(
                              child: _bar(
                                index: index,
                                bucket: bucket,
                                value: bucket.durationMs / ceiling,
                                width: columnWidth,
                                selected: index == selected,
                                colors: colors,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (selected != null)
                    _valueLabel(
                      context,
                      colors,
                      buckets[selected],
                      selected,
                      ceiling,
                      axisWidth,
                      plotWidth,
                      tooltipRoom,
                    ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: GtSpacing.s2),
        Padding(
          padding: EdgeInsets.only(left: axisWidth),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scaler = MediaQuery.textScalerOf(context);
              final width = constraints.maxWidth;
              final columnWidth = width / buckets.length;
              final last = buckets.length - 1;
              // 只减少横轴刻度。保留首尾两根柱的标签，避免窄屏或大字号时叠字。
              final spacing = switch (widget.period) {
                ReadingTrendPeriod.week => 30.0,
                ReadingTrendPeriod.month => 42.0,
                ReadingTrendPeriod.year => 24.0,
              };
              final monthly = widget.period == ReadingTrendPeriod.month;
              final available = monthly ? width : width - columnWidth;
              final intervals = (available / scaler.scale(spacing))
                  .floor()
                  .clamp(1, monthly ? 6 : last);
              final naturalWidth = scaler.scale(38);
              final labelWidth = math.min(naturalWidth, (width + 20) / 2);

              Widget tick(int index) {
                final date = buckets[index].date;
                final text = switch (widget.period) {
                  ReadingTrendPeriod.week =>
                    index == last ? '今天' : _weekdays[date.weekday - 1],
                  ReadingTrendPeriod.month => '${date.month}/${date.day}',
                  ReadingTrendPeriod.year =>
                    index == 0 || index == last
                        ? '${date.month}月'
                        : '${date.month}',
                };
                final center = columnWidth * (index + .5);
                final label = Text(
                  text,
                  style: labelStyle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                );
                return Positioned(
                  left: (center - labelWidth / 2).clamp(
                    -10.0,
                    width - labelWidth + 10,
                  ),
                  width: labelWidth,
                  child: labelWidth < naturalWidth
                      ? FittedBox(fit: BoxFit.scaleDown, child: label)
                      : label,
                );
              }

              return SizedBox(
                height: scaler.scale(16),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (var i = 0; i <= intervals; i++)
                      tick((i * last / intervals).round()),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _label(DateTime date) => widget.period == ReadingTrendPeriod.year
      ? '${date.year}年${date.month}月'
      : _dayLabel(date);

  Widget _bar({
    required int index,
    required ReadingTrendBucket bucket,
    required double value,
    required double width,
    required bool selected,
    required GtColors colors,
  }) {
    // 普通柱使用独立的实色，避免与卡片底色混合后偏灰。
    final color = selected ? colors.actionPrimary : colors.home.trendBar;
    final dense = widget.period == ReadingTrendPeriod.month;
    return Semantics(
      label: '${_label(bucket.date)}，${_tooltipDuration(bucket.durationMs)}',
      selected: selected,
      child: GtButton.raw(
        key: ValueKey('statistics-trend-bar-$index'),
        onPressed: () => _select(index),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            width: math.min(26, width * (dense ? .72 : .53)),
            height: _plotHeight * value,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(dense ? 2 : 4),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _valueLabel(
    BuildContext context,
    GtColors colors,
    ReadingTrendBucket bucket,
    int index,
    int ceiling,
    double axis,
    double width,
    double room,
  ) {
    final label = _tooltipDuration(bucket.durationMs);
    final style = GtText.caption(colors.onPrimary).copyWith(fontSize: 11);
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final bubbleWidth = math.min(width, painter.width + 14);
    final height = painter.height + 6;
    painter.dispose();
    final center = width * (index + .5) / widget.buckets.length;
    final left = (center - bubbleWidth / 2).clamp(0.0, width - bubbleWidth);
    final top = math.max(
      0.0,
      room + _plotHeight * (1 - bucket.durationMs / ceiling) - height - 5,
    );
    return Positioned(
      left: axis + left,
      top: top,
      width: bubbleWidth,
      child: IgnorePointer(
        child: Semantics(
          liveRegion: true,
          child: Container(
            key: const ValueKey('statistics-trend-value'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: colors.actionPrimary,
              borderRadius: BorderRadius.circular(6),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, style: style, maxLines: 1, softWrap: false),
            ),
          ),
        ),
      ),
    );
  }
}
