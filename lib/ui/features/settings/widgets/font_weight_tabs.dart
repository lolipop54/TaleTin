import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_liquid_tabs.dart';

/// 三个选项共用胶囊底框，选中项用内层胶囊标明。
/// 每个标签始终按对应字重显示。
class FontWeightTabs extends StatelessWidget {
  const FontWeightTabs({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    const pillRadius = BorderRadius.all(Radius.circular(GtRadius.pill));
    final colors = context.gtColors;
    return DecoratedBox(
      decoration: BoxDecoration(color: colors.subtle, borderRadius: pillRadius),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: GtLiquidTabs(
          index: const [400, 500, 700].indexOf(value),
          fill: colors.surface,
          row: (moving) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (weight, label) in const [
                (400, '正常'),
                (500, '半粗'),
                (700, '加粗'),
              ])
                Expanded(
                  child: Semantics(
                    selected: value == weight,
                    child: GtButton(
                      key: ValueKey('font-weight-$weight'),
                      style: GtButton.compactStyle.copyWith(
                        padding: const WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        ),
                        shape: const WidgetStatePropertyAll(
                          RoundedRectangleBorder(borderRadius: pillRadius),
                        ),
                        backgroundColor: WidgetStatePropertyAll(
                          !moving && value == weight
                              ? colors.surface
                              : Colors.transparent,
                        ),
                        foregroundColor: WidgetStatePropertyAll(
                          value == weight
                              ? colors.textPrimary
                              : colors.textSecondary,
                        ),
                      ),
                      onPressed: () {
                        if (value != weight) onChanged(weight);
                      },
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.values[weight ~/ 100 - 1],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
