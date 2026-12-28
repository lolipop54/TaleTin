import 'package:flutter/material.dart';

import '../../../../domain/models/reading_settings.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_press_surface.dart';
import 'reader_sheet.dart';

class ReaderMarginControls extends StatelessWidget {
  const ReaderMarginControls({
    super.key,
    required this.margins,
    required this.adjustment,
    required this.onAdjust,
  });
  final ReaderPageMargins margins;
  final ReaderMarginAdjustment adjustment;
  final void Function(ReaderMarginEdge, int) onAdjust;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final paper = ReaderSheet.backgroundOf(context);
    final capsuleFill = Color.lerp(paper, colors.textPrimary, .06)!;
    final buttonFill = Color.lerp(paper, colors.textPrimary, .13)!;
    final textStyle = TextStyle(fontSize: 14, color: colors.textPrimary);
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(14);
    // Windows 可显示三位数，给数字预留足够宽度，避免加到 100 时突然缩小。
    final numberWidth =
        scaledFontSize *
        (adjustment == ReaderMarginAdjustment.desktop ? 1.8 : 1.4);
    Widget cell(ReaderMarginEdge edge, String label) {
      final value = margins.valueOf(edge).toInt();
      Widget step(int delta) {
        final enabled = delta > 0 ? value < adjustment.maximum : value > 0;
        final action = delta > 0 ? '增大' : '减小';
        return Flexible(
          flex: 2,
          child: GtButton.raw(
            key: ValueKey('margin-${edge.name}-$delta'),
            tooltip: '$action$label',
            showTooltipOnWindows: false,
            onPressed: enabled ? () => onAdjust(edge, delta) : null,
            borderRadius: BorderRadius.circular(24),
            child: SizedBox(
              width: 40,
              height: 44,
              // 圆底贴点击区外沿，让加号右侧和名称左侧共用 8dp 留白。
              child: Align(
                alignment: delta > 0
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: GtPressSurface(
                  enabled: enabled,
                  decoration: BoxDecoration(
                    color: buttonFill,
                    shape: BoxShape.circle,
                  ),
                  child: Container(
                    width: 29,
                    height: 29,
                    alignment: Alignment.center,
                    child: Icon(
                      delta > 0 ? Icons.add : Icons.remove,
                      size: 18,
                      semanticLabel: '$action$label',
                      color: enabled ? colors.textPrimary : colors.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      return Container(
        key: ValueKey('margin-capsule-${edge.name}'),
        decoration: ShapeDecoration(
          color: capsuleFill,
          shape: const StadiumBorder(),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(label, maxLines: 1, style: textStyle),
              ),
            ),
            const SizedBox(width: 4),
            // 右侧整组靠边，达到正常按钮宽度后，多出的空间留在名称与减号之间。
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    step(-1),
                    Flexible(
                      child: SizedBox(
                        width: numberWidth,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('$value', maxLines: 1, style: textStyle),
                        ),
                      ),
                    ),
                    step(1),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        // 沿用原有列数断点（默认字号每列 134dp），按设置面板可用宽度判断。
        final minColumnWidth = 106 + scaledFontSize * 2;
        final count = box.maxWidth >= 4 * minColumnWidth ? 4 : 2;
        const labels = ['左边距', '右边距', '上边距', '下边距'];
        return Column(
          children: [
            for (var start = 0; start < labels.length; start += count) ...[
              if (start > 0) const SizedBox(height: 8),
              Row(
                spacing: 8,
                children: [
                  for (var i = start; i < start + count; i++)
                    Expanded(
                      child: cell(ReaderMarginEdge.values[i], labels[i]),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}
