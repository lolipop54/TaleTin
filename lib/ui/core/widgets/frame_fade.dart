import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

const pageFadeDuration = Duration(milliseconds: 200);

/// 保存上一次已经画出的 Flutter 画面，不复制带 Provider、滚动状态的子树。
/// 平台视图必须使用阅读器自己的原生截图交接，不能使用这个组件截图。
ui.Image? captureFlutterFrame(GlobalKey key) {
  final boundary = key.currentContext?.findRenderObject();
  if (boundary is! RenderRepaintBoundary ||
      !boundary.hasSize ||
      boundary.size.isEmpty) {
    return null;
  }
  return boundary.toImageSync(
    pixelRatio: MediaQuery.devicePixelRatioOf(key.currentContext!),
  );
}

/// 除了 Image，子组件绘制的内容也可能依赖异步资源。只在切换画面时等待。
abstract interface class FrameFadeParticipant {
  Future<void> prepareForFade();
}

class FrameFade extends StatefulWidget {
  const FrameFade({
    super.key,
    required this.revision,
    required this.child,
    this.ready = true,
    this.waitForImages = false,
    this.privateScope,
    this.background,
  });
  final bool ready, waitForImages;
  // 跨隐私范围时只用纯色遮挡，不捕获也不重放原书架。
  final bool? privateScope;
  final Color? background;
  final Object? revision;
  final Widget child;
  @override
  State<FrameFade> createState() => FrameFadeState();
}

class FrameFadeState extends State<FrameFade>
    with SingleTickerProviderStateMixin {
  final _boundary = GlobalKey();
  late final _opacity = AnimationController(
    vsync: this,
    duration: pageFadeDuration,
  );
  ui.Image? _cover;
  int _version = 0;
  bool _shield = false;
  bool get busy => _shield || _cover != null;

  void _dropImage() {
    final old = _cover;
    _cover = null;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void didUpdateWidget(FrameFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    final crossing = oldWidget.privateScope != widget.privateScope;
    final changed = crossing || oldWidget.revision != widget.revision;
    if (!changed && (!busy || oldWidget.ready == widget.ready)) return;
    final version = ++_version;
    if (!widget.waitForImages && MediaQuery.disableAnimationsOf(context)) {
      _opacity.stop();
      _dropImage();
      _shield = false;
      return;
    }
    if (changed) {
      // 快速连点时截取屏幕上正在显示的合成画面，不回跳到第一次的截图。
      if (crossing) {
        _dropImage();
        _shield = true;
      } else if (!_shield && (_cover == null || _opacity.isAnimating)) {
        final next = captureFlutterFrame(_boundary);
        if (next != null) {
          _dropImage();
          _cover = next;
        }
      }
    }
    if (!busy) return;
    _opacity.value = 1;
    if (!widget.ready) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(version));
  }

  Future<void> _reveal(int version) async {
    if (!mounted || version != _version) return;
    if (widget.waitForImages) {
      // 此时新列表已完成布局和滚动定位。只等视口内的封面，复用 Image
      // 正在读取的同一个缓存项。损坏的图片由原组件显示占位，也算完成。
      final bounds = _boundary.currentContext!.findRenderObject()! as RenderBox;
      final pending = <Future<void>>[];
      void collect(Element node) {
        if (node case StatefulElement(
          state: final FrameFadeParticipant participant,
        )) {
          pending.add(participant.prepareForFade());
        }
        if (node.widget case Image image) {
          final box = node.findRenderObject();
          if (box is RenderBox &&
              box.hasSize &&
              (box.localToGlobal(Offset.zero, ancestor: bounds) & box.size)
                  .overlaps(Offset.zero & bounds.size)) {
            pending.add(precacheImage(image.image, node, onError: (_, _) {}));
          }
          return;
        }
        node.visitChildren(collect);
      }

      _content.currentContext?.visitChildElements(collect);
      if (pending.isNotEmpty) {
        await Future.wait(pending);
        if (!mounted || version != _version) return;
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    if (!mounted || version != _version) return;
    if (!MediaQuery.disableAnimationsOf(context)) {
      try {
        await _opacity.reverse(from: 1).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted || version != _version) return;
    setState(() {
      _shield = false;
      _dropImage();
    });
  }

  final _content = GlobalKey();
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    key: _boundary,
    child: Stack(
      fit: StackFit.passthrough,
      children: [
        KeyedSubtree(key: _content, child: widget.child),
        if (busy)
          Positioned.fill(
            child: AbsorbPointer(
              child: FadeTransition(
                opacity: _opacity,
                child: _shield
                    ? ColoredBox(color: widget.background!)
                    : RawImage(image: _cover, fit: BoxFit.fill),
              ),
            ),
          ),
      ],
    ),
  );

  @override
  void dispose() {
    ++_version;
    _opacity.dispose();
    _cover?.dispose();
    super.dispose();
  }
}
