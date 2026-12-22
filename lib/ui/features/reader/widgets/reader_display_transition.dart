import 'dart:async';
import 'dart:ui' as ui;

import 'turn_trace.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../core/diagnostics/reader_turn_state_diagnostics.dart';
import '../../../../engine/layout/layout_work_gate.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/widgets/book_loading.dart';
import '../../../core/widgets/frame_fade.dart';

typedef NativeReadingFrame = ({ui.Image image, Rect bounds});

/// 先留下旧正文图像，再准备新显示；新位置和画面都就绪才撤掉遮盖。
class ReaderDisplayTransition extends StatefulWidget {
  // 仅排版显示切换的旧画面允许接收滚动。开书、进度跳转和尺寸重排仍拦截输入。
  static bool switchingDisplay(BuildContext context) {
    final s = context.findAncestorStateOfType<_ReaderDisplayTransitionState>();
    return s != null && s._cover != null && s._smooth && s._finished == null;
  }

  static bool isCovering(BuildContext context) {
    final state = context
        .findAncestorStateOfType<_ReaderDisplayTransitionState>();
    return state != null &&
        (state._loading ||
            state._capturing ||
            state._revealing ||
            state._cover != null);
  }

  static Future<void> captureForJump(GlobalKey key) async {
    final state = key.currentState;
    if (state is _ReaderDisplayTransitionState) {
      await state._captureForJump();
    }
  }

  static Future<void> finishJump(
    GlobalKey key, {
    bool immediate = false,
  }) async {
    final state = key.currentState;
    if (state is _ReaderDisplayTransitionState) {
      // 进度跳转仍走真实绘制确认，确认后直接交接，不等遮盖淡出。
      if (immediate && state._finished != null) state._smooth = false;
      await state._finished?.future;
    }
  }

  const ReaderDisplayTransition({
    super.key,
    required this.display,
    required this.child,
    required this.ready,
    required this.captureNative,
    this.loadingBackground,
    this.loadingRevision,
    this.reflow,
    this.viewport,
    this.spread,
    this.appearance,
    this.onReadable,
    this.onPresented,
    this.onWorkChanged,
  });
  final Object display;

  /// 简化分页的单页／双页切换在新布局上屏后直接交接。
  final bool? spread;

  /// 字体、字号和间距重排仍只保留旧页，不增加淡化。
  final Object? reflow;
  final Object? appearance;

  /// 简化／原书排版切换显示加载动画；其它重排仍按原规则保留旧画面。
  final Object? loadingRevision;
  final VoidCallback? onReadable;
  final VoidCallback? onPresented;

  /// 从旧页截图开始直到揭页结束，原书后台任务共用这段前台工作状态。
  final ValueChanged<bool>? onWorkChanged;
  final Size? viewport;
  final Widget child;
  final bool Function() ready;
  final Future<NativeReadingFrame?> Function() captureNative;
  final Color? loadingBackground;
  @override
  State<ReaderDisplayTransition> createState() =>
      _ReaderDisplayTransitionState();
}

class _ReaderDisplayTransitionState extends State<ReaderDisplayTransition>
    with SingleTickerProviderStateMixin {
  late final _opacity = AnimationController(
    vsync: this,
    value: 1,
    duration: pageFadeDuration,
  );
  Completer<void>? _finished;
  bool _smooth = false, _revealing = false;
  final _boundary = GlobalKey();
  final _layoutWorkOwner = Object();
  late Widget _shown = widget.child;
  late Size? _shownSize = widget.viewport;

  void _showLatest() {
    _shown = widget.child;
    _shownSize = widget.viewport;
  }

  ui.Image? _cover;
  bool _capturing = false;
  bool _loading = false;
  bool _opening = false;
  int _version = 0;
  Timer? _check;
  Future<void>? _jumpCapture;

  Future<void> _captureForJump() =>
      _jumpCapture ??= _captureJump().whenComplete(() => _jumpCapture = null);

  Future<void> _captureJump() async {
    _finished ??= Completer<void>();
    _smooth = true;
    _revealing = false;
    _opacity.stop();
    _opacity.value = 1;
    try {
      await _capture(widget.captureNative, forJump: true);
    } catch (_) {
      _finished?.complete();
      _finished = null;
      rethrow;
    }
    // 同章 WebView 跳转也必须等旧图盖住后才能开始改变位置。
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  void initState() {
    super.initState();
    // 路由负责开书加载层的淡出，内层首屏不重复播放第二段淡化。
    _loading = widget.loadingBackground != null && !widget.ready();
    _opening = _loading;
    ReaderTurnStateDiagnostics.attach(
      this,
      'display',
      () => {
        'mounted': mounted,
        'capturing': _capturing,
        'loading': _loading,
        'revealing': _revealing,
        'opening': _opening,
        'cover': _cover != null,
        'checking': _check != null,
        'completionStored': _finished != null,
        'version': _version,
        'animating': _opacity.isAnimating,
        'animationValue': _opacity.value,
      },
      observeStalls: true,
    );
    _smooth = _loading;
    if (_loading) LayoutWorkGate.hold(_layoutWorkOwner);
    if (_loading) widget.onWorkChanged?.call(true);
    _scheduleReady();
  }

  @override
  void didUpdateWidget(ReaderDisplayTransition old) {
    super.didUpdateWidget(old);
    if (old.loadingRevision != widget.loadingRevision &&
        widget.loadingBackground != null) {
      // 模式切换先盖加载层，再让新正文布局，不截取或显示准备中的页面。
      ++_version;
      _opacity.stop();
      _opacity.value = 1;
      _capturing = _revealing = false;
      _loading = _smooth = true;
      LayoutWorkGate.hold(_layoutWorkOwner);
      widget.onWorkChanged?.call(true);
      final cover = _cover;
      _cover = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => cover?.dispose());
      _showLatest();
    } else if (old.display != widget.display ||
        old.appearance != widget.appearance) {
      traceTurn('load display-change ${widget.display}');
      _smooth = true;
      unawaited(_capture(old.captureNative));
    } else if (old.spread != widget.spread) {
      _smooth = false;
      unawaited(_capture(old.captureNative));
    } else if (old.reflow != widget.reflow || old.viewport != widget.viewport) {
      unawaited(_capture(old.captureNative));
    } else if (!_capturing) {
      _showLatest();
    }
    _scheduleReady();
  }

  Future<void> _capture(
    Future<NativeReadingFrame?> Function() native, {
    bool forJump = false,
  }) async {
    LayoutWorkGate.hold(_layoutWorkOwner);
    widget.onWorkChanged?.call(true);
    // 连续调整时继续保留最初的确认画面，不再截取尚未准备好的中间正文。
    // 系统栏/字体设置在首屏准备中到达时，不能把正在跳动的方块截成静图。
    if (_loading) {
      _showLatest();
      _scheduleReady();
      return;
    }
    if (_capturing) return;
    _opacity.stop();
    _opacity.value = 1;
    _revealing = false;
    ++_version;
    if (_cover != null) {
      _showLatest();
      _scheduleReady();
      return;
    }
    final version = _version;
    _capturing = true;
    final ui.Image image;
    try {
      image = await _captureImage(native);
    } catch (error, stack) {
      if (!mounted || version != _version) return;
      setState(() {
        _capturing = false;
        // 跨屏或改变窗口大小时，旧正文可能还无法截图。此时让新正文继续
        // 准备，沿用加载层保护交接，避免始终停留在旧尺寸并拦住操作。
        _loading = !forJump && widget.loadingBackground != null;
        _smooth = false;
        _showLatest();
      });
      if (_loading) {
        _scheduleReady();
      } else {
        LayoutWorkGate.release(_layoutWorkOwner);
        widget.onWorkChanged?.call(false);
      }
      if (forJump) rethrow;
      AppErrors.report(error, stack, operation: '截取阅读切换画面失败', notify: false);
      return;
    }
    if (!mounted || version != _version) {
      image.dispose();
      return;
    }
    setState(() {
      _cover?.dispose();
      _cover = image;
      _capturing = false;
      _showLatest();
    });
    _scheduleReady();
  }

  Future<ui.Image> _captureImage(
    Future<NativeReadingFrame?> Function() native,
  ) async {
    final boundary =
        _boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final size = boundary.size;
    // Flutter 画布保留上下信息；原生正文另外取得，避免平台视图截图缺正文。
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final base = await traceTurnStep(
      'load capture-flutter',
      () => boundary.toImage(pixelRatio: ratio),
    );
    final NativeReadingFrame? frame;
    try {
      frame = await traceTurnStep('load capture-native', native);
    } catch (_) {
      base.dispose();
      rethrow;
    }
    if (frame == null) return base;
    try {
      final recorder = ui.PictureRecorder();
      // 单独录制整页，原生正文按原位置覆盖进去。
      final pageCanvas = Canvas(recorder)..scale(ratio);
      pageCanvas.drawImageRect(
        base,
        Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()),
        Offset.zero & size,
        Paint(),
      );
      pageCanvas.drawImageRect(
        frame.image,
        Offset.zero &
            Size(frame.image.width.toDouble(), frame.image.height.toDouble()),
        frame.bounds,
        Paint(),
      );
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(
          (size.width * ratio).ceil(),
          (size.height * ratio).ceil(),
        );
      } finally {
        picture.dispose();
      }
    } finally {
      frame.image.dispose();
      base.dispose();
    }
  }

  void _scheduleReady() {
    if ((_cover == null && !_loading) ||
        _capturing ||
        _check != null ||
        _revealing) {
      return;
    }
    _check = Timer(const Duration(milliseconds: 16), () {
      _check = null;
      if (!mounted) return;
      if (!widget.ready()) {
        _scheduleReady();
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.ready()) {
          _scheduleReady();
          return;
        }
        ReaderTurnStateDiagnostics.record('display.ready');
        traceTurn('load display-readable ${widget.display}');
        unawaited(_reveal());
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  Future<void> _reveal() async {
    if (_revealing) return;
    _revealing = true;
    ReaderTurnStateDiagnostics.record('display.reveal.begin');
    final version = _version;
    final cover = _cover;
    if (_smooth &&
        (cover != null ||
            (_loading && (!_opening || widget.onReadable == null))) &&
        !MediaQuery.disableAnimationsOf(context)) {
      try {
        await _opacity.reverse(from: 1).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted || version != _version) return;
    final finished = _finished;
    _finished = null;
    setState(() {
      _cover = null;
      _loading = false;
      _opening = false;
      _smooth = false;
      _revealing = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      cover?.dispose();
      finished?.complete();
      if (mounted && version == _version) {
        ReaderTurnStateDiagnostics.record('display.reveal.end');
        widget.onPresented?.call();
        widget.onReadable?.call();
        LayoutWorkGate.release(_layoutWorkOwner);
        widget.onWorkChanged?.call(false);
      }
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // 旋转时先在旧尺寸下截图，再把新约束交给正文，避免先重排后才记位置。
      Positioned.fill(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: _shownSize?.width,
          maxWidth: _shownSize?.width,
          minHeight: _shownSize?.height,
          maxHeight: _shownSize?.height,
          child: RepaintBoundary(key: _boundary, child: _shown),
        ),
      ),
      if (_cover != null)
        Positioned.fill(
          child: AbsorbPointer(
            child: FadeTransition(
              opacity: _opacity,
              child: RawImage(image: _cover, fit: BoxFit.fill),
            ),
          ),
        ),
      if (_loading)
        Positioned.fill(
          child: AbsorbPointer(
            child: FadeTransition(
              opacity: _opacity,
              child: ColoredBox(
                color: widget.loadingBackground!,
                child: Center(
                  child: BookLoading(label: _opening ? '打开书籍中...' : '切换排版中...'),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  @override
  void dispose() {
    ReaderTurnStateDiagnostics.detach(this);
    LayoutWorkGate.release(_layoutWorkOwner);
    ++_version;
    _check?.cancel();
    _opacity.dispose();
    _cover?.dispose();
    _finished?.complete();
    _finished = null;
    super.dispose();
  }
}
