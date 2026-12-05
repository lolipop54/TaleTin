import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../domain/repositories/reading_controls_repository.dart';

class TurnDurationPicker extends StatefulWidget {
  const TurnDurationPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final int value;
  final ValueChanged<int> onChanged;

  @override
  State<TurnDurationPicker> createState() => _TurnDurationPickerState();
}

class _TurnDurationPickerState extends State<TurnDurationPicker> {
  final _anchor = GlobalKey();
  bool _open = false;

  Future<void> _show() async {
    if (_open) return;
    _open = true;
    final box = _anchor.currentContext!.findRenderObject()! as RenderBox;
    final navigator = Navigator.of(context, rootNavigator: true);
    final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
    final anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    final theme = Theme.of(context);
    final initial = widget.value;
    var draft = initial;
    final animationsOff = MediaQuery.disableAnimationsOf(context);
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        barrierDismissible: true,
        barrierColor: Colors.transparent,
        transitionDuration: Duration(milliseconds: animationsOff ? 0 : 150),
        pageBuilder: (context, animation, secondary) => LayoutBuilder(
          builder: (context, constraints) {
            final padding = MediaQuery.paddingOf(context);
            final room = constraints.biggest;
            final left = padding.left + 8,
                right = room.width - padding.right - 8;
            final top = padding.top + 8,
                bottom = room.height - padding.bottom - 8;
            if (right <= left || bottom <= top + 2) {
              return const SizedBox.shrink();
            }
            final width = math.min(anchor.width + 16, right - left);
            final scaled = MediaQuery.textScalerOf(context).scale(14);
            // 五行，矮窗口按可用高度收紧，不挤动原来的设置列表。
            final height = math.min(
              math.max(30.0, scaled + 14) * 5 + 2,
              bottom - top,
            );
            final x = (anchor.right - width).clamp(left, right - width);
            final y = (anchor.center.dy - height / 2).clamp(
              top,
              bottom - height,
            );
            final extent = (height - 2) / 5;
            final reveal = animation.drive(
              CurveTween(curve: Curves.easeOutCubic),
            );
            return Stack(
              children: [
                Positioned(
                  left: x,
                  top: y,
                  width: width,
                  height: height,
                  child: FadeTransition(
                    opacity: reveal,
                    child: ScaleTransition(
                      alignment: Alignment(
                        1,
                        (2 * (anchor.center.dy - y) / height - 1).clamp(
                          -1.0,
                          1.0,
                        ),
                      ),
                      scale: reveal.drive(Tween(begin: .8, end: 1.0)),
                      child: Theme(
                        data: theme,
                        child: _TurnDurationWheel(
                          value: initial,
                          extent: extent,
                          onChanged: (value) => draft = value,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        transitionBuilder: (_, _, _, child) => child,
      );
      if (mounted && draft != initial) widget.onChanged(draft);
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final width = 38 + 5 * MediaQuery.textScalerOf(context).scale(12) * .6;
    final radius = BorderRadius.circular(6);
    return Semantics(
      button: true,
      label: '翻页动画时长',
      value: '${widget.value} 毫秒',
      child: InkWell(
        key: const ValueKey('page-turn-duration-field'),
        borderRadius: radius,
        mouseCursor: SystemMouseCursors.click,
        hoverColor: theme.platform == TargetPlatform.windows
            ? Colors.transparent
            : null,
        onTap: _show,
        child: SizedBox(
          width: width,
          height: 48,
          child: Center(
            child: Container(
              key: _anchor,
              height: math.max(
                30,
                MediaQuery.textScalerOf(context).scale(12) + 12,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: colors.outlineVariant),
              ),
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${widget.value}ms',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Icon(
                      Icons.keyboard_arrow_down,
                      size: 15,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TurnDurationWheel extends StatefulWidget {
  const _TurnDurationWheel({
    required this.value,
    required this.extent,
    required this.onChanged,
  });

  final int value;
  final double extent;
  final ValueChanged<int> onChanged;

  @override
  State<_TurnDurationWheel> createState() => _TurnDurationWheelState();
}

class _TurnDurationWheelState extends State<_TurnDurationWheel> {
  static const _last =
      (PageTurnTiming.maxMs - PageTurnTiming.minMs) ~/ PageTurnTiming.stepMs;
  late int _selected =
      (widget.value - PageTurnTiming.minMs) ~/ PageTurnTiming.stepMs;
  late final _wheel = FixedExtentScrollController(initialItem: _selected);

  void _step(int index) => _wheel.jumpToItem(index.clamp(0, _last));

  void _close() {
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _wheel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final wheel = Material(
      key: const ValueKey('page-turn-duration-wheel'),
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      elevation: 5,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowUp) {
            _step(_selected + (key == LogicalKeyboardKey.arrowDown ? 1 : -1));
          } else if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.escape) {
            if (event is KeyDownEvent) _close();
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Container(
                height: widget.extent,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
            ),
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                },
              ),
              child: ListWheelScrollView.useDelegate(
                controller: _wheel,
                itemExtent: widget.extent,
                diameterRatio: 3,
                physics: const FixedExtentScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                onSelectedItemChanged: (index) {
                  setState(() => _selected = index);
                  widget.onChanged(
                    PageTurnTiming.minMs + index * PageTurnTiming.stepMs,
                  );
                },
                childDelegate: ListWheelChildBuilderDelegate(
                  childCount: _last + 1,
                  builder: (context, index) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => index == _selected ? _close() : _step(index),
                    child: Center(
                      child: Text(
                        '${PageTurnTiming.minMs + index * PageTurnTiming.stepMs}ms',
                        style: TextStyle(
                          fontSize: 14,
                          color: index == _selected
                              ? colors.onSecondaryContainer
                              : colors.onSurfaceVariant,
                          fontWeight: index == _selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return MouseRegion(cursor: SystemMouseCursors.click, child: wheel);
  }
}
