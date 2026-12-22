part of 'page_turn_area.dart';

extension _PageTurnAnimation on _PageTurnAreaState {
  Future<void> _animateTo(
    double target, {
    bool cornerTap = false,
    bool tap = false,
    bool fast = false,
  }) async {
    _stallEvent('animation.begin');
    final turnLog = _turnLog;
    turnLog?.event('animation.begin', [_offset, target, tap, cornerTap]);
    final watch = readerPerformanceEnabled ? (Stopwatch()..start()) : null;
    final from = _offset;
    final progressFrom = _foldProgress;
    final spread = _followsSpreadCorner ? _fold?.spread : null;
    final size = spread?.leafSize ?? _foldSize;
    final fromLeft = !widget.spread && _direction == PageTurnDirection.backward;
    final corner = Offset(
      size.width,
      _edgeCurl ? _edgeOriginY! : (_fromTop ? 0 : size.height),
    );
    // 从上一帧画出的纸角或纸边开始收尾。
    final touch = _touchPosition;
    final touchFrom = touch == null
        ? corner
        : _followsSpreadCorner || _settledTouch
        ? spread?.boundCornerTouch(touch, fromTop: _fromTop) ?? touch
        : PageFold.dragTouch(
            size,
            corner,
            touch,
            backward: fromLeft,
            edgeCurl: _edgeCurl,
          );
    final unfolded = fromLeft ? target != 0 : target == 0;
    final touchTo = Offset(unfolded ? size.width : -size.width, corner.dy);
    _settledTouch = true;
    final inkCenter = _inkCenter;
    final rapid = fast || _pendingFollowUp != null;
    // 漫画点翻时大面积留白很常见。两端保留速度，防止纸边还在计时，
    // 屏幕上却已连续多帧停在同一列像素。其他书籍、拖翻和燃烬沿用原曲线。
    final pictureTap = tap && widget.pictureBook && inkCenter == null;
    final pageCurve = pictureTap
        ? (cornerTap
              ? const Cubic(.35, .21, .65, .79)
              : const Cubic(.27, .4, .74, .84))
        : cornerTap
        ? Curves.easeInOutCubic
        : Curves.easeOutCubic;
    // 普通燃烬先慢后快；快翻和取消仍从当前半径按原有节奏收尾。
    final curve = CurvedAnimation(
      parent: _controller,
      curve: inkCenter != null && target != 0 && !rapid
          ? Curves.easeIn
          : pageCurve,
    );
    final animation = Tween<double>(begin: from, end: target).animate(curve);
    final inkFrom = _inkRadius;
    final inkBounds = _fold?.paperBounds(size) ?? (Offset.zero & size);
    final inkTo = inkCenter == null || target == 0
        ? 0.0
        : InkWashReveal.fullRadius(
            inkBounds.size,
            inkCenter - inkBounds.topLeft,
          );
    VoidCallback? afterAdvance;
    void listener() {
      if (!mounted) return;
      afterAdvance?.call();
      _offset = animation.value;
      if (inkCenter != null) {
        _inkRadius = inkFrom + (inkTo - inkFrom) * curve.value;
        _motion.value++;
        turnLog?.event('animation.tick', [_controller.value, _offset]);
        return;
      }
      _touchPosition = cornerTap
          ? PageFold.tapCornerTouch(
              size,
              curve.value,
              backward: fromLeft,
              fromTop: _fromTop,
            )
          : PageFold.settleTouch(
              touchFrom,
              touchTo,
              curve.value,
              unfolded: unfolded,
            );
      _foldProgress =
          progressFrom + ((target == 0 ? 0 : 1) - progressFrom) * curve.value;
      _motion.value++;
      turnLog?.event('animation.tick', [_controller.value, _offset]);
    }

    final duration =
        inkCenter != null && MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : target == 0
        ? readerTurnDuration
        : rapid
        ? _rapidTurnDuration
        : Duration(
            milliseconds: widget.animationDurationMs ?? readerTurnDurationMs,
          );
    _controller
      ..stop()
      ..duration = duration
      ..reset()
      ..addListener(listener);
    traceTurn(
      'animation begin $_traceInput from=$from target=$target '
      'durationMs=${_controller.duration?.inMilliseconds} tap=$tap',
    );
    // 点击发生在两次刷新之间，第一次显示直接画出一帧位移，避免再画一张原页。
    final rate = View.of(context).display.refreshRate;
    final start = pictureTap && duration.inMicroseconds > 0 && rate > 0
        ? (1000000 / rate / duration.inMicroseconds).clamp(0.0, .15)
        : null;
    var playback = _controller.forward(from: start);
    if (target != 0 && duration > _rapidTurnDuration) {
      void shortenRemaining() {
        afterAdvance = null;
        if (!_controller.isAnimating ||
            duration * (1 - _controller.value) <= _rapidTurnDuration) {
          return;
        }
        playback = _controller.animateTo(1, duration: _rapidTurnDuration);
      }

      _shortenTurn = () {
        _shortenTurn = null;
        // 两帧之间重启动画，下一帧会从零计时，纸面停在上一帧的位置。
        // 先让原动画走完这一帧，再从刚算出的进度收尾。回调只属于这次动画。
        final phase = WidgetsBinding.instance.schedulerPhase;
        if (phase == SchedulerPhase.idle ||
            phase == SchedulerPhase.postFrameCallbacks) {
          afterAdvance = shortenRemaining;
        } else {
          shortenRemaining();
        }
      };
    }
    try {
      while (true) {
        final playing = playback;
        try {
          await playing.orCancel;
          break;
        } on TickerCanceled {
          if (identical(playing, playback)) break;
        }
      }
    } finally {
      _shortenTurn = null;
      _stallEvent('animation.end');
      turnLog?.event('animation.end', [_controller.value]);
      if (watch != null) {
        readerPerf(
          '${widget.traceLabel}.${widget.effect.name}.animation',
          watch.elapsedMicroseconds,
          {'cancelled': _controller.value < 1},
        );
      }
      traceTurn('animation end $_traceInput value=${_controller.value}');
      _controller.removeListener(listener);
      curve.dispose();
    }
  }
}
