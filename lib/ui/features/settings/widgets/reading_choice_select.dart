import 'package:flutter/material.dart';
import 'package:forui/forui.dart';

/// 阅读设置共用的小型下拉框，随系统字号调整显示。
class ReadingChoiceSelect<T extends Object> extends StatelessWidget {
  const ReadingChoiceSelect({
    super.key,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
  });

  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final field = context.theme.selectStyle.fieldStyles.sm;
    final labelStyle = field.contentTextStyle
        .resolve({})
        .copyWith(
          fontSize: 12,
          height: 1,
          leadingDistribution: TextLeadingDistribution.even,
        );
    final compact = field.copyWith(
      constraints: const BoxConstraints(minHeight: 30),
      contentPadding: const EdgeInsetsGeometryDelta.value(
        EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      ),
      contentTextStyle: FVariants.all(labelStyle),
      // 输入框也用隐藏提示的基线排版。字号不同时，放大系统文字会把当前值推低。
      hintTextStyle: FVariants.all(labelStyle),
      border: FVariants.all(field.border.resolve({})),
    );
    final scaler = MediaQuery.textScalerOf(context);
    // 保留短选项的原宽度。当前值和菜单按同一组最长文字留位，切换后不会跳宽。
    var textWidth = 3 * scaler.scale(12);
    final measure = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    );
    for (final option in options) {
      measure.text = TextSpan(text: label(option), style: labelStyle);
      measure.layout();
      if (measure.width > textWidth) textWidth = measure.width;
    }
    measure.dispose();
    // 42dp 包含左右内边距、箭头和编辑框的光标余量。
    final width = 42 + textWidth.ceilToDouble();
    // 面板的 MediaQuery 只有面板大小；菜单画在根浮层，避让边缘时也要用整窗尺寸。
    return MediaQuery.fromView(
      view: View.of(context),
      child: SizedBox(
        width: width,
        child: FSelect<T>.rich(
          format: label,
          control: FSelectControl.lifted(
            value: value,
            onChange: (next) {
              if (next != null) onChanged(next);
            },
          ),
          // 中文笔画中心比行框中心稍低，在框内余量中略向上对齐。
          textAlignVertical: const TextAlignVertical(y: -0.08),
          // 外层最小高度只约束点击区域，箭头也要撑起可见边框。
          suffixBuilder: (context, style, variants) => SizedBox(
            height: 30,
            child: Center(
              widthFactor: 1,
              child: FSelect.defaultIconBuilder(context, style, variants),
            ),
          ),
          style: FSelectStyleDelta.delta(
            fieldStyles: FVariants.all(compact),
            contentStyle: const FSelectContentStyleDelta.delta(
              padding: EdgeInsetsGeometryDelta.value(
                EdgeInsets.symmetric(vertical: 3),
              ),
            ),
          ),
          mouseCursor: SystemMouseCursors.click,
          fieldAnchor: Alignment.bottomRight,
          contentAnchor: Alignment.topRight,
          contentOverlayLocation: OverlayChildLocation.rootOverlay,
          contentConstraints: FPortalConstraints.tightFor(width: width + 8),
          children: [
            for (final option in options)
              FSelectItem<T>(
                value: option,
                title: Center(
                  child: Text(
                    label(option),
                    style: const TextStyle(fontSize: 12, height: 1),
                  ),
                ),
                suffixBuilder: (_, _) => null,
                style: FItemStyleDelta.delta(
                  // 默认会在标题右边给后缀留一段间距，纯文字选项要左右对称。
                  contentStyle: const FItemContentStyleDelta.delta(
                    middleSpacing: 0,
                    unsuffixedPadding: EdgeInsetsGeometryDelta.value(
                      EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    ),
                  ),
                  contentDecoration: option == value
                      ? FVariants.all(
                          ShapeDecoration(
                            shape: RoundedSuperellipseBorder(
                              borderRadius: context.theme.style.borderRadius.md,
                            ),
                            color: context.theme.colors.secondary,
                          ),
                        )
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
