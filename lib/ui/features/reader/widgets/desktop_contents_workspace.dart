import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/reading_controls_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../core/theme/gt_tokens.dart';
import '../view_models/reader_view_model.dart';
import '../view_models/reading_shortcuts.dart';
import 'contents/contents_panel.dart';
import 'contents/contents_pin.dart';
import 'reader_desktop_layout.dart';
import 'reader_desktop_region.dart';
import 'reader_toolbar.dart';

enum _ShortcutContents { opening, open }

class DesktopContentsWorkspace extends ConsumerStatefulWidget {
  const DesktopContentsWorkspace({
    super.key,
    required this.bookId,
    required this.enabled,
    required this.pinned,
    required this.ready,
    required this.child,
  });
  final String bookId;
  final bool enabled, pinned, ready;
  final Widget child;

  @override
  ConsumerState<DesktopContentsWorkspace> createState() =>
      DesktopContentsWorkspaceState();
}

class DesktopContentsWorkspaceState
    extends ConsumerState<DesktopContentsWorkspace> {
  final _listFocus = FocusNode(debugLabel: '目录列表');
  final _drawerFocus = FocusNode(debugLabel: '侧栏');
  final _bodyFocus = FocusNode(debugLabel: '正文');
  final _options = DesktopOptionNavigation();
  Timer? _enter, _leave;
  int _request = 0;
  _ShortcutContents? _shortcut;
  FocusNode? get rightShortcutListFocus =>
      !widget.enabled && _shortcut == _ShortcutContents.open
      ? _listFocus
      : null;
  bool _overEdge = false, _overDrawer = false, _hoverOpened = false;
  bool _pinBusy = false, _prepared = false;

  final _pointers = <int>{};
  bool get _pinned => widget.enabled && widget.pinned;
  ReaderState get _reader => ref.read(readerProvider);
  ReaderViewModel get _vm => ref.read(readerProvider.notifier);
  bool get _temporary =>
      !_pinned && widget.enabled && _reader.panel == ReaderPanel.contents;
  bool get _available =>
      widget.ready &&
      _reader.selection == null &&
      _reader.note == null &&
      !_reader.panelCovered &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    FocusManager.instance.addListener(_focusChanged);
    if (_pinned) _preparePinned();
  }

  @override
  void didUpdateWidget(DesktopContentsWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.pinned != widget.pinned ||
        oldWidget.bookId != widget.bookId) {
      cancelPending();
      _shortcut = null;
    }
    if ((!oldWidget.enabled || !oldWidget.pinned) && _pinned && !_prepared) {
      _preparePinned();
    }
    if (!widget.enabled && oldWidget.enabled) {
      _hoverOpened = _prepared = false;
      _leave?.cancel();
    }
  }

  void _preparePinned() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_pinned || _prepared) return;
      if (await _prepare() && mounted && _pinned) {
        setState(() => _prepared = true);
      }
    });
  }

  Future<bool> _prepare() async {
    try {
      await prepareReaderPanel(
        context,
        ProviderScope.containerOf(context),
        widget.bookId,
        ReaderPanel.contents,
      );
      return true;
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '准备左侧目录失败');
      if (mounted) _vm.showNotice('目录准备失败，请重试');
      return false;
    }
  }

  void cancelPending() {
    _enter?.cancel();
    ++_request;
    if (_shortcut == _ShortcutContents.opening) _shortcut = null;
  }

  Future<void> toggleContentsShortcut([bool Function()? canOpen]) async {
    if (_pinned || _pinBusy || _editing) return;
    if (_reader.panel == ReaderPanel.contents) {
      // 工具栏或悬停打开的目录不接受快捷键关闭，也不能被它接管。
      if (_shortcut == _ShortcutContents.open) {
        cancelPending();
        _vm.closePanel(collapseControls: true);
        _bodyFocus.requestFocus();
      }
      return;
    }
    if (_shortcut == _ShortcutContents.opening) {
      cancelPending();
      return;
    }
    if (canOpen == null || !_available || !canOpen()) return;
    cancelPending();
    final request = _request;
    _shortcut = _ShortcutContents.opening;
    final ready = await _prepare();
    if (!mounted || request != _request) return;
    if (!ready ||
        !_available ||
        _pinned ||
        _pinBusy ||
        !canOpen() ||
        _editing) {
      _shortcut = null;
      return;
    }
    _shortcut = _ShortcutContents.open;
    _hoverOpened = false;
    if (widget.enabled) setState(() => _prepared = true);
    _vm.openPanel(
      ReaderPanel.contents,
      contentsTab: 0,
      showControls: !widget.enabled,
    );
    _focusList();
  }

  Future<void> open({bool hover = false}) async {
    if (hover && _shortcut == _ShortcutContents.opening) return;
    cancelPending();
    final request = _request;
    final before = _reader;
    if (!_available) return;
    if ((_pinned || _temporary) && _prepared) {
      if (!_pinned && !hover && before.controlsVisible) {
        _dismiss();
        return;
      }
    } else if (!await _prepare()) {
      return;
    }
    if (!mounted ||
        request != _request ||
        !_available ||
        (hover && (!_overEdge || _reader.controlsVisible)) ||
        _reader.panel != before.panel ||
        _reader.controlsVisible != before.controlsVisible) {
      return;
    }
    setState(() => _prepared = true);
    _hoverOpened = hover;
    if (_pinned) {
      if (_reader.panel != ReaderPanel.none) _vm.closePanel();
    } else {
      _vm.openPanel(ReaderPanel.contents, showControls: before.controlsVisible);
    }
    if (!hover) _focusList();
  }

  void _focusList() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted &&
        (_pinned || _reader.panel == ReaderPanel.contents) &&
        _listFocus.context != null) {
      _listFocus.requestFocus();
    }
  });

  bool get _editing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx?.widget is EditableText ||
        ctx?.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _key(KeyEvent event) {
    if (!mounted ||
        !_available ||
        (_reader.panel != ReaderPanel.contents && !_pinned) ||
        event.synthesized) {
      return KeyEventResult.ignored;
    }
    final kb = HardwareKeyboard.instance;
    if (kb.isAltPressed ||
        kb.isControlPressed ||
        kb.isMetaPressed ||
        kb.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = ReadingShortcuts.keyForEvent(event);
    final escape = key == LogicalKeyboardKey.escape;
    if (ref.read(readingShortcutsProvider).actionFor(key) ==
        ReadingShortcutAction.contents) {
      if (_editing) return KeyEventResult.ignored;
      if (event is KeyDownEvent) unawaited(toggleContentsShortcut());
      return KeyEventResult.handled;
    }
    if (escape && _temporary) {
      if (event is KeyDownEvent) _dismiss();
      return KeyEventResult.handled;
    }
    if (escape && !_editing && _drawerFocus.hasFocus && _pinned) {
      if (event is KeyDownEvent) _bodyFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _dismiss({bool showControls = false}) {
    cancelPending();
    _leave?.cancel();
    _hoverOpened = false;
    if (_temporary) {
      _vm.closePanel();
      if (showControls && !_reader.controlsVisible) _vm.toggleControls();
      _bodyFocus.requestFocus();
    }
  }

  void _focusChanged() {
    if (mounted && _hoverOpened && !_overDrawer && !_overEdge) _scheduleClose();
  }

  void _scheduleClose() {
    _leave?.cancel();
    if (!_hoverOpened ||
        _overDrawer ||
        _overEdge ||
        _pointers.isNotEmpty ||
        _editing) {
      return;
    }
    _leave = Timer(const Duration(milliseconds: 250), () {
      if (mounted &&
          _available &&
          _temporary &&
          !_overDrawer &&
          !_overEdge &&
          _pointers.isEmpty &&
          !_editing) {
        _dismiss();
      }
    });
  }

  void _edge(PointerEnterEvent event) {
    if (event.kind != PointerDeviceKind.mouse || event.buttons != 0) return;
    _overEdge = true;
    _leave?.cancel();
    _enter?.cancel();
    if (_reader.panel != ReaderPanel.none || _reader.controlsVisible) return;
    _enter = Timer(const Duration(milliseconds: 150), () {
      if (mounted &&
          _overEdge &&
          _available &&
          !_reader.controlsVisible &&
          _reader.panel == ReaderPanel.none) {
        unawaited(open(hover: true));
      }
    });
  }

  Future<void> _pin() async {
    if (_pinBusy) return;
    final pin = !_pinned;
    setState(() => _pinBusy = true);
    try {
      // 右侧子设置先保存。设置落盘后再切换目录，失败时保留原来的面板。
      if (!pin && _reader.panelCovered) {
        final close = _options.finish;
        if (close == null || !await close() || !mounted) return;
      }
      await ref
          .read(readingControlsProvider.notifier)
          .change(desktopContentsPinned: pin);
      if (!mounted ||
          ref.read(readingControlsProvider).value?.desktopEdgeContents !=
              true) {
        return;
      }
      if (!pin && _reader.panel != ReaderPanel.contents) {
        _vm.openPanel(
          ReaderPanel.contents,
          showControls: _reader.controlsVisible,
        );
      }
      _shortcut = null;
      _hoverOpened = !pin;
      if (pin && _reader.panel == ReaderPanel.contents) {
        _vm.closePanel();
        _bodyFocus.requestFocus();
      }
      if (!pin) _scheduleClose();
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '保存目录固定状态失败');
      if (mounted) _vm.showNotice('目录固定状态没有保存');
    } finally {
      if (mounted) setState(() => _pinBusy = false);
    }
  }

  Future<bool> back() async {
    if (_options.key.currentState?.canPop() == true) {
      await _options.key.currentState!.maybePop();
      return true;
    }
    if (!_temporary) return false;
    _dismiss();
    return true;
  }

  @override
  void dispose() {
    cancelPending();
    _leave?.cancel();
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    FocusManager.instance.removeListener(_focusChanged);
    _bodyFocus.dispose();
    _listFocus.dispose();
    _drawerFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(readerProvider);
    ref.listen(readerProvider, (prev, next) {
      if (_shortcut == _ShortcutContents.opening &&
          (next.panel != ReaderPanel.none ||
              next.controlsVisible ||
              next.note != null ||
              next.selection != null)) {
        cancelPending();
      }
      if (prev?.note != null && next.note == null) {
        // 编辑框在这一帧末尾才移除；等它释放焦点，再把整组阅读快捷键交回正文。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
          final current = _reader;
          if (current.note == null &&
              current.panel == ReaderPanel.none &&
              !current.controlsVisible &&
              !current.panelCovered &&
              _bodyFocus.context != null &&
              !(_drawerFocus.hasFocus && _editing)) {
            _bodyFocus.requestFocus();
          }
        });
      }
      if (!_pinned &&
          widget.enabled &&
          next.panel == ReaderPanel.contents &&
          prev?.panel != next.panel &&
          !_prepared) {
        // 子设置切回目录前已经通过同一个入口备好数据。
        _prepared = true;
      }
      if (_pinned &&
          !_pinBusy &&
          next.panel == ReaderPanel.contents &&
          prev?.panel != next.panel) {
        // 从子设置自己的工具栏切回目录时也只聚焦已有的左栏。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pinned && _reader.panel == ReaderPanel.contents) {
            _vm.closePanel();
            _focusList();
          }
        });
      }
      if (prev?.panel == ReaderPanel.contents &&
          next.panel != ReaderPanel.contents) {
        _shortcut = null;
        _hoverOpened = false;
        if (!_pinned && !_pinBusy) {
          _overDrawer = false;
          _pointers.clear();
          if (next.panel == ReaderPanel.none &&
              next.note == null &&
              _drawerFocus.hasFocus) {
            _bodyFocus.requestFocus();
          }
        }
        _leave?.cancel();
      }
    });
    final media = MediaQuery.of(context);
    final visible =
        widget.enabled && (_pinned || state.panel == ReaderPanel.contents);
    final bars = !_pinned && state.controlsVisible;

    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(300.0, box.maxWidth * .42);
        // 窄窗预留能容纳图标工具栏的宽度；极窄时目录和阅读区各自可滚动。
        final gutter = _pinned
            ? math.min(width, math.max(160.0, box.maxWidth - 390))
            : 0.0;
        final area = Size(box.maxWidth - gutter, box.maxHeight);
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              left: gutter,
              child: ClipRect(
                child: MediaQuery(
                  data: media.copyWith(size: area),
                  child: DesktopReaderRegion(
                    options: _options,
                    bodyFocus: _bodyFocus,
                    pinned: _pinned,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Listener(
                          onPointerDown: (_) {
                            if (_drawerFocus.hasFocus &&
                                !_temporary &&
                                !state.controlsVisible &&
                                state.note == null) {
                              _bodyFocus.requestFocus();
                            }
                          },
                          child: widget.child,
                        ),
                        if (widget.enabled ||
                            state.panelCovered ||
                            _options.key.currentState?.canPop() == true)
                          IgnorePointer(
                            ignoring: !state.panelCovered,
                            child: ExcludeFocus(
                              excluding: !state.panelCovered,
                              child: Navigator(
                                key: _options.key,
                                requestFocus: false,
                                onGenerateRoute: (_) => PageRouteBuilder<void>(
                                  opaque: false,
                                  pageBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (visible && !_pinned)
              Positioned.fill(
                top: bars ? readerDesktopHeaderHeight : 0,
                bottom: bars ? readerDesktopProgressHeight : 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (tap) {
                    final x = tap.localPosition.dx / box.maxWidth;
                    _dismiss(
                      showControls:
                          _hoverOpened &&
                          x >= GtReadingTapZones.previousEdge &&
                          x <= GtReadingTapZones.nextEdge,
                    );
                  },
                ),
              ),
            Positioned(
              key: const ValueKey('desktop-contents-slot'),
              left: 0,
              width: _pinned ? gutter : width,
              top: bars ? readerDesktopHeaderHeight : 0,
              bottom: bars ? readerDesktopProgressHeight : 0,
              child: IgnorePointer(
                ignoring: !visible,
                // 进出共用同一棵目录树，动画中途重新展开也保留焦点和滚动位置。
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: visible ? 1 : 0),
                  curve: Curves.easeOutCubic,
                  duration: media.disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  builder: (_, amount, child) => amount == 0 && !visible
                      ? const SizedBox.shrink()
                      : FractionalTranslation(
                          translation: Offset(amount - 1, 0),
                          child: child,
                        ),
                  child: MouseRegion(
                    key: const ValueKey('desktop-contents-drawer'),
                    onEnter: (_) {
                      _overDrawer = true;
                      _leave?.cancel();
                    },
                    onExit: (_) {
                      _overDrawer = false;
                      _scheduleClose();
                    },
                    child: Listener(
                      onPointerDown: (e) => _pointers.add(e.pointer),
                      onPointerUp: (e) {
                        _pointers.remove(e.pointer);
                        _scheduleClose();
                      },
                      onPointerCancel: (e) {
                        _pointers.remove(e.pointer);
                        _scheduleClose();
                      },
                      child: Focus(
                        focusNode: _drawerFocus,
                        skipTraversal: true,
                        child: Material(
                          color: context.gtColors.surface,
                          child: DecoratedBox(
                            // 列表会绘制自己的底色，分隔线要最后画才不会被盖住。
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              border: Border(
                                right: BorderSide(
                                  color: context.gtColors.borderSubtle,
                                ),
                              ),
                            ),
                            child: !_prepared
                                ? const SizedBox.expand()
                                : TooltipVisibility(
                                    visible: false,
                                    child: PanelContents(
                                      state: state,
                                      bookId: widget.bookId,
                                      listFocus: _listFocus,
                                      pinButton: ContentsPin(
                                        pinned: _pinned,
                                        onPressed: _pinBusy ? null : _pin,
                                      ),
                                      onJumped: () {
                                        if (mounted && _temporary) {
                                          _vm.closePanel(
                                            collapseControls: true,
                                          );
                                        }
                                      },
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
            // 保持边缘感应区挂载。关闭目录时鼠标若还在原位，不会被误判为重新进入。
            if (widget.enabled && !_pinned && widget.ready)
              Positioned(
                key: const ValueKey('desktop-contents-edge'),
                left: 0,
                top: 0,
                bottom: 0,
                width: 6,
                child: MouseRegion(
                  opaque: false,
                  hitTestBehavior: HitTestBehavior.translucent,
                  onEnter: _edge,
                  onExit: (_) {
                    _overEdge = false;
                    _enter?.cancel();
                    _scheduleClose();
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}
