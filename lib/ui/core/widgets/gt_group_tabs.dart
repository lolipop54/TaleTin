import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/gt_tokens.dart';
import 'gt_button.dart';
import 'gt_icon.dart';

/// 书架和导入弹窗共享标签外观及滚动手势，选中动作由调用方决定。
class GtGroupTabs {
  GtGroupTabs(BuildContext context)
    : windows = defaultTargetPlatform == TargetPlatform.windows,
      dark = Theme.of(context).brightness == Brightness.dark,
      font = MediaQuery.textScalerOf(context).scale(13),
      behavior = ScrollConfiguration.of(context);
  final bool windows, dark;
  final double font;
  final ScrollBehavior behavior;
  double get height =>
      math.max(windows ? 30.0 : 28.0, (font * 1.25).ceil() + 10.0);
  double get spacing => windows ? 8 : 6;
  final radius = BorderRadius.circular(GtRadius.pill);
  // 两层的文字字重与间距一致，只用选中颜色覆盖液面经过的部分。
  Widget labelBody(String label, bool selected, bool showLock, Color color) =>
      Container(
        alignment: Alignment.center,
        height: height,
        padding: EdgeInsets.symmetric(horizontal: windows ? 13 : 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showLock) ...[
              GtIcon(GtIcons.shelfGroupLock, size: font * 1.25, color: color),
              const SizedBox(width: 3),
            ],
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: GtText.body(
                color,
                weight: selected ? FontWeight.w600 : FontWeight.w500,
              ).copyWith(fontSize: 13, height: 1.25),
            ),
          ],
        ),
      );
  Widget tab(
    Key key,
    String label,
    bool selected,
    bool moving,
    VoidCallback onTap, {
    bool showLock = false,
  }) {
    final chip = GtPalette.shelfChip(dark: dark, selected: selected && !moving);
    return GtButton.raw(
      key: key,
      borderRadius: radius,
      onPressed: onTap,
      selected: selected,
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, color: chip.fill),
        child: labelBody(label, selected, showLock, chip.label),
      ),
    );
  }

  Widget scroll(Widget row, {Key? key, EdgeInsets? padding}) =>
      ScrollConfiguration(
        behavior: behavior.copyWith(
          scrollbars: false,
          dragDevices: {
            ...behavior.dragDevices,
            if (windows) PointerDeviceKind.mouse,
          },
        ),
        child: SingleChildScrollView(
          key: key,
          scrollDirection: Axis.horizontal,
          padding: padding,
          child: windows
              ? Builder(
                  builder: (context) => Listener(
                    // 指针停在胶囊的间隙也能滚动，点击间隙仍不触发任何按钮。
                    behavior: HitTestBehavior.opaque,
                    // 触控板横滚由 Scrollable 自己处理，普通鼠标滚轮只在有溢出时接管。
                    onPointerSignal: (event) {
                      if (event is! PointerScrollEvent ||
                          event.scrollDelta.dx != 0) {
                        return;
                      }
                      final position = Scrollable.of(context).position;
                      if (position.maxScrollExtent <= 0) return;
                      GestureBinding.instance.pointerSignalResolver.register(
                        event,
                        (_) => position.pointerScroll(event.scrollDelta.dy),
                      );
                    },
                    child: row,
                  ),
                )
              : row,
        ),
      );
}
