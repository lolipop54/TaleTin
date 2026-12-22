part of 'scroll_window.dart';

/// 首次列表布局就使用目标距离，不先画零位置再在下一帧跳过去。
class _AnchorScrollController extends ScrollController {
  _AnchorScrollController() : super(keepScrollOffset: false);
  double landingOffset = 0;
  @override
  double get initialScrollOffset => landingOffset;
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _AnchorScrollPosition(
    physics: physics,
    context: context,
    initialPixels: landingOffset,
    oldPosition: oldPosition,
  );
}

class _AnchorScrollPosition extends ScrollPositionWithSingleContext {
  _AnchorScrollPosition({
    required super.physics,
    required super.context,
    required super.initialPixels,
    super.oldPosition,
  }) : super(keepScrollOffset: false);
  double pendingCorrection = 0;
  bool alignAfterLayout = false;
  double? _correctedPixels;

  void landAt(double target) {
    goIdle();
    pendingCorrection = 0;
    _correctedPixels = null;
    // 此时目标正文已备好。即使复用同一棵列表，也要通知视口按新位置布局。
    if (pixels != target) forcePixels(target);
  }

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    final held = super.hold(holdCancelCallback);
    final binding = WidgetsBinding.instance;
    if (binding.resamplingEnabled) {
      // 惯性刚结束或被手指按停时，给取样器接下来两个刷新时刻，让已到达的
      // 触摸及时交给正常的拖动识别；手指按住不动时不持续请求刷新。
      binding.scheduleFrameCallback((_) {
        if (identical(activity, held)) binding.scheduleFrame();
      });
    }
    return held;
  }

  @override
  bool applyViewportDimension(double viewportDimension) {
    if (pendingCorrection != 0) {
      if (alignAfterLayout) {
        _correctedPixels = pixels + pendingCorrection;
      } else {
        correctBy(pendingCorrection);
        pendingCorrection = 0;
      }
    }
    return super.applyViewportDimension(viewportDimension);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // 惯性先推进。等新列表算出尺寸和自己的位置修正之后，再用新坐标
    // 落回原句；返回 false 让视口在同一帧按修正后的距离排版。
    if (_correctedPixels case final target?) {
      _correctedPixels = null;
      pendingCorrection = 0;
      final next = target.clamp(minScrollExtent, maxScrollExtent);
      if ((next - pixels).abs() > .00001) {
        correctBy(next - pixels);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
