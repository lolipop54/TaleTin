import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../../platform/channels/windows_wheel_modifier.dart';
import '../../../../core/diagnostics/reader_turn_state_diagnostics.dart';
import '../view_models/reading_shortcuts.dart';
import 'reader_desktop_region.dart';

/// 只处理正文的输入，让面板、弹窗和输入框继续使用自己的键鼠操作。
class DesktopReadingInput extends StatelessWidget {
  const DesktopReadingInput({
    super.key,
    required this.scrolling,
    required this.enabled,
    required this.onTurn,
    this.onPageKey,
    this.onPageWheel,
    required this.onScroll,
    this.onZoom,
    this.canContinueZoom,
    this.readWheelModifier,
    this.readShortcuts,
    this.onShortcut,
    this.canStopAutomatic,
    this.reverseReading = false,
    required this.child,
  });

  final bool scrolling;
  final bool Function() enabled;
  final bool Function()? canContinueZoom;
  final ValueChanged<bool> onTurn;
  final ValueChanged<bool>? onPageKey;
  final ValueChanged<PointerScrollEvent>? onPageWheel;
  final ValueChanged<double> onScroll;
  final void Function(double delta, Offset position)? onZoom;
  final WheelModifier Function()? readWheelModifier;
  final ReadingShortcuts Function()? readShortcuts;
  final ValueChanged<ReadingShortcutAction>? onShortcut;
  final bool Function()? canStopAutomatic;
  final bool reverseReading;
  final Widget child;
  static final _directionKeys = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
  };

  WheelModifier get _keyboardModifier {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return WheelModifier.other;
    }
    return keyboard.isControlPressed
        ? WheelModifier.control
        : WheelModifier.none;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.synthesized || _keyboardModifier != WheelModifier.none) {
      return KeyEventResult.ignored;
    }
    final key = ReadingShortcuts.keyForEvent(event);
    var action = (readShortcuts?.call() ?? ReadingShortcuts.defaults).actionFor(
      key,
    );
    if (reverseReading) {
      if (key == LogicalKeyboardKey.arrowLeft &&
          action == ReadingShortcutAction.previousPage) {
        action = ReadingShortcutAction.nextPage;
      } else if (key == LogicalKeyboardKey.arrowRight &&
          action == ReadingShortcutAction.nextPage) {
        action = ReadingShortcutAction.previousPage;
      } else if (key == LogicalKeyboardKey.pageDown && action == null) {
        action = ReadingShortcutAction.nextPage;
      }
    }
    // 改键后，旧方向键不能落回 Flutter 默认的正文滚动操作。
    if (action == null && !_directionKeys.contains(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    if (action == null) return KeyEventResult.handled;
    final stoppingAutomatic =
        action == ReadingShortcutAction.automatic &&
        canStopAutomatic?.call() == true;
    if (!stoppingAutomatic && !enabled()) return KeyEventResult.handled;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      switch (action) {
        case ReadingShortcutAction.previousPage
            when !scrolling || reverseReading:
          (onPageKey ?? onTurn)(false);
        case ReadingShortcutAction.scrollUp when scrolling:
          onTurn(false);
        case ReadingShortcutAction.nextPage when !scrolling || reverseReading:
          (onPageKey ?? onTurn)(true);
        case ReadingShortcutAction.scrollDown when scrolling:
          onTurn(true);
        case ReadingShortcutAction.contents ||
                ReadingShortcutAction.listening ||
                ReadingShortcutAction.automatic ||
                ReadingShortcutAction.exit
            when event is KeyDownEvent:
          onShortcut?.call(action);
        default:
          break;
      }
    }
    return KeyEventResult.handled;
  }

  void _onWheel(PointerSignalEvent event) {
    if (readerTurnStateDiagnosticsEnabled && event is PointerScrollEvent) {
      ReaderTurnStateDiagnostics.wheelSignal('bodyHit', event);
    }
    if (event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.dy == 0) {
      return;
    }
    // 正文在等待或被面板遮住时，也不能绕过材料准备直接滚动内部列表。
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      event.respond(allowPlatformDefault: false);
      if (readerTurnStateDiagnosticsEnabled) {
        runZoned(
          () => _dispatchWheel(event),
          zoneValues: {#readerWheel: ReaderTurnStateDiagnostics.wheelId(event)},
        );
      } else {
        _dispatchWheel(event);
      }
    });
  }

  void _dispatchWheel(PointerScrollEvent event) {
    final allowed = enabled();
    if (readerTurnStateDiagnosticsEnabled) {
      ReaderTurnStateDiagnostics.record('wheel.resolved', {
        'inputAllowed': allowed,
      });
    }
    final modifier = readWheelModifier?.call() ?? _keyboardModifier;
    // 上一次缩小还在备图时只接收后续缩放，不放开翻页和滚动。
    if (!allowed &&
        !(modifier == WheelModifier.control &&
            (canContinueZoom?.call() ?? false))) {
      return;
    }
    final delta = event.scrollDelta.dy;
    if (readerTurnStateDiagnosticsEnabled) {
      ReaderTurnStateDiagnostics.record('wheel.dispatch', {
        'modifier': modifier.name,
        'mode': scrolling ? 'scroll' : 'page',
        'direction': delta > 0 ? 'forward' : 'backward',
      });
    }
    if (modifier == WheelModifier.control) {
      onZoom?.call(delta, event.position);
    } else if (modifier == WheelModifier.none) {
      if (scrolling) {
        onScroll(delta);
      } else if (onPageWheel case final turn?) {
        turn(event);
      } else {
        onTurn(delta > 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: DesktopReaderRegion.of(context)?.bodyFocus,
    autofocus: true,
    onKeyEvent: _onKey,
    child: Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        // 半透明命中层先处理滚轮信号，点击、拖动仍交给下面的正文。
        // 内部 ScrollView 的默认滚轮实现会越过 PDF 已准备页的边界。
        Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerSignal: _onWheel,
          ),
        ),
      ],
    ),
  );
}
