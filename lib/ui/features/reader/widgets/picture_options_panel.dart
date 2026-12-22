import 'package:flutter/material.dart';

import '../../../../domain/models/picture_reading.dart';
import '../../../core/widgets/gt_switch.dart';
import '../../settings/widgets/reading_choice_select.dart';
import '../../settings/widgets/settings_row.dart';

class PictureOptionsPanel extends StatelessWidget {
  const PictureOptionsPanel({
    super.key,
    required this.options,
    required this.onChange,
  });
  final PictureOptions options;
  final ValueChanged<PictureOptions Function(PictureOptions)> onChange;

  @override
  Widget build(BuildContext context) {
    final p = options;
    Widget toggle(
      String label,
      bool value,
      PictureOptions Function(PictureOptions, bool) set,
    ) => SettingsRow(
      label: label,
      divider: false,
      trailing: GtSwitch(
        value: value,
        onChanged: (v) => onChange((o) => set(o, v)),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsRow(
          label: '翻页方向',
          divider: false,
          trailing: ReadingChoiceSelect(
            value: p.direction,
            options: PictureDirection.values,
            label: (v) => switch (v) {
              PictureDirection.book => '跟随书籍',
              PictureDirection.left => '从左到右',
              PictureDirection.right => '从右到左',
            },
            onChanged: (v) => onChange((o) => o.copyWith(direction: v)),
          ),
        ),
        SettingsRow(
          label: '分页显示',
          divider: false,
          trailing: ReadingChoiceSelect(
            value: p.fit,
            options: PictureFit.values,
            label: (v) => v == PictureFit.contain ? '完整显示' : '铺满屏幕',
            onChanged: (v) => onChange((o) => o.copyWith(fit: v)),
          ),
        ),
        SettingsRow(
          label: '拆分双页',
          divider: false,
          trailing: ReadingChoiceSelect(
            value: p.split,
            options: PictureSplit.values,
            label: (v) => switch (v) {
              PictureSplit.off => '关闭',
              PictureSplit.auto => '自动',
              PictureSplit.all => '所有横图',
            },
            onChanged: (v) => onChange((o) => o.copyWith(split: v)),
          ),
        ),
        if (p.split != PictureSplit.off)
          toggle('滚动时也拆分', p.splitScroll, (o, v) => o.copyWith(splitScroll: v)),
        toggle('横屏双页', p.spread, (o, v) => o.copyWith(spread: v)),
        if (p.spread) ...[
          toggle('封面单独显示', p.singleCover, (o, v) => o.copyWith(singleCover: v)),
          toggle('双页错开一页', p.offset, (o, v) => o.copyWith(offset: v)),
          toggle('横图单独显示', p.detectWide, (o, v) => o.copyWith(detectWide: v)),
        ],
        SettingsRow(
          label: '滚动页间距',
          divider: false,
          trailing: ReadingChoiceSelect<double>(
            value: p.gap,
            options: ({
              0.0,
              2.0,
              4.0,
              8.0,
              12.0,
              16.0,
              24.0,
              32.0,
              p.gap,
            }.toList()..sort()),
            label: (v) => '${v.round()} px',
            onChanged: (v) => onChange((o) => o.copyWith(gap: v)),
          ),
        ),
      ],
    );
  }
}
