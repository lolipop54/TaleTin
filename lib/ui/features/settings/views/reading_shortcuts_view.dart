import 'dart:async';

import 'package:flutter/gestures.dart' show kPrimaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/reading_controls_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_app_bar.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_vertically_centered_text.dart';
import '../../reader/view_models/reading_shortcuts.dart';
import '../widgets/settings_row.dart';

/// 应用设置和阅读器各自提供页头，录入和保存共用同一个组件。
class ReadingShortcutsView extends ConsumerStatefulWidget {
  const ReadingShortcutsView({super.key, this.readerFrame, this.onBack});

  final Widget Function(Widget title, Widget reset, Widget rows)? readerFrame;
  final VoidCallback? onBack;

  @override
  ConsumerState<ReadingShortcutsView> createState() => _ReadingShortcutsState();
}

class _ReadingShortcutsState extends ConsumerState<ReadingShortcutsView>
    with SingleTickerProviderStateMixin {
  final _captureFocus = FocusNode(debugLabel: '快捷键面板');
  final _buttonFocus = {
    for (final action in ReadingShortcutAction.values) action: FocusNode(),
  };
  late final _blink = AnimationController(
    vsync: this,
    value: 1,
    lowerBound: .5,
    duration: const Duration(milliseconds: 650),
  );
  late final AppLifecycleListener _lifecycle;
  ReadingShortcutAction? _editing;
  LogicalKeyboardKey? _pressedCandidate;
  bool _saving = false;
  Timer? _noticeTimer;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () => _cancel(restoreFocus: false),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateBlink();
  }

  void _updateBlink() {
    if (_editing != null && !MediaQuery.disableAnimationsOf(context)) {
      if (!_blink.isAnimating) _blink.repeat(reverse: true);
    } else {
      _blink.value = 1;
    }
  }

  void _showNotice(String message) {
    _noticeTimer?.cancel();
    setState(() => _notice = message);
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  void _select(ReadingShortcutAction action) {
    if (_editing == action) {
      _cancel();
      return;
    }
    setState(() => _editing = action);
    _captureFocus.requestFocus();
    _updateBlink();
    _showNotice('请设置快捷键');
  }

  void _cancel({bool restoreFocus = true}) {
    final action = _editing;
    if (action == null) return;
    _noticeTimer?.cancel();
    setState(() {
      _editing = null;
      _notice = null;
    });
    _updateBlink();
    if (restoreFocus && _captureFocus.hasPrimaryFocus) {
      _buttonFocus[action]!.requestFocus();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = ReadingShortcuts.keyForEvent(event);
    // 保存可能比松键更早完成，按住空格时不能让余下的重复事件再次激活键帽。
    if (key == _pressedCandidate && event is! KeyDownEvent) {
      if (event is KeyUpEvent) _pressedCandidate = null;
      return KeyEventResult.handled;
    }
    if (_editing case final action?) {
      if (key == LogicalKeyboardKey.tab) {
        _cancel();
        return KeyEventResult.ignored;
      }
      if (!_saving && event is KeyDownEvent && !event.synthesized) {
        final keyboard = HardwareKeyboard.instance;
        if (!keyboard.isControlPressed &&
            !keyboard.isShiftPressed &&
            !keyboard.isAltPressed &&
            !keyboard.isMetaPressed) {
          if (ReadingShortcuts.canAssign(key)) {
            _pressedCandidate = key;
            unawaited(_save(action, key));
          } else {
            _showNotice('请选择一个可用的单键');
          }
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent && !event.synthesized) {
        final back = widget.onBack;
        if (back != null) {
          back();
        } else {
          unawaited(Navigator.maybePop(context));
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _save([
    ReadingShortcutAction? action,
    LogicalKeyboardKey? key,
  ]) async {
    if (action == null) {
      _cancel(restoreFocus: false);
    } else {
      final shortcuts = ref.read(readingShortcutsProvider);
      final owner = shortcuts.actionFor(key!);
      if (owner == action) {
        _cancel();
        return;
      }
      if (owner != null) {
        _showNotice(ReadingShortcutConflict(owner).message(key));
        return;
      }
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(readingControlsProvider.notifier)
          .change(
            updateDesktopShortcuts: (saved) => action == null
                ? const {}
                : ReadingShortcuts.fromPreference(saved).withKey(action, key!),
          );
      if (mounted) _cancel();
    } on ReadingShortcutConflict catch (conflict) {
      if (mounted) _showNotice(conflict.message(key!));
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '保存快捷键失败', notify: false);
      if (mounted) _showNotice('快捷键未保存，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _noticeTimer?.cancel();
    _blink.dispose();
    _captureFocus.dispose();
    for (final focus in _buttonFocus.values) {
      focus.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shortcuts = ref.watch(readingShortcutsProvider);
    final colors = context.gtColors;
    const title = GtVerticallyCenteredText('快捷键');
    final reset = Padding(
      padding: const EdgeInsetsDirectional.only(end: GtSpacing.s3),
      child: Center(
        widthFactor: 1,
        child: GtButton.icon(
          tooltip: '恢复默认',
          style: GtButton.compactIconStyle,
          onPressed: _saving ? null : () => unawaited(_save()),
          icon: const Icon(Icons.restart_alt),
        ),
      ),
    );
    final rows = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final action in ReadingShortcutAction.values)
            SettingsRow(
              label: action.label,
              trailing: _keyButton(action, shortcuts.keyFor(action)),
              divider: false,
            ),
        ],
      ),
    );
    final frame =
        widget.readerFrame?.call(title, reset, rows) ??
        Scaffold(
          appBar: GtAppBar.settings(title: title, actions: [reset]),
          body: SafeArea(child: SingleChildScrollView(child: rows)),
        );
    return Focus(
      autofocus: true,
      focusNode: _captureFocus,
      onKeyEvent: _onKey,
      onFocusChange: (focused) {
        if (!focused) _cancel(restoreFocus: false);
      },
      child: Stack(
        children: [
          frame,
          if (_notice case final message?)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: IgnorePointer(
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.textPrimary,
                      borderRadius: BorderRadius.circular(GtRadius.pill),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Text(
                        message,
                        style: GtText.caption(colors.surface),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _keyButton(ReadingShortcutAction action, LogicalKeyboardKey key) {
    final active = action == _editing;
    final colors = context.gtColors;
    final label = ReadingShortcuts.keyLabel(key);
    final width = 22 + 6 * MediaQuery.textScalerOf(context).scale(12);
    final radius = BorderRadius.circular(8);
    return TapRegion(
      groupId: this,
      onTapOutside: active ? (_) => _cancel(restoreFocus: false) : null,
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons != kPrimaryMouseButton) _cancel();
        },
        child: Semantics(
          button: true,
          enabled: !_saving,
          label: '${action.label}，$label',
          onTap: _saving ? null : () => _select(action),
          excludeSemantics: true,
          child: Material(
            color: active ? colors.actionPrimary : colors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(
                color: active ? colors.actionPrimary : colors.borderSubtle,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              focusNode: _buttonFocus[action],
              mouseCursor: _saving
                  ? SystemMouseCursors.basic
                  : SystemMouseCursors.click,
              onTap: _saving ? null : () => _select(action),
              child: SizedBox(
                width: width,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 34),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 5,
                    ),
                    child: Center(
                      child: FadeTransition(
                        opacity: active
                            ? _blink
                            : const AlwaysStoppedAnimation(1),
                        child: Text(
                          label,
                          textAlign: TextAlign.center,
                          style: GtText.caption(
                            active
                                ? Theme.of(context).colorScheme.onPrimary
                                : colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
