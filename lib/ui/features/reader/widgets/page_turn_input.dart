part of 'page_turn_area.dart';

extension _PageTurnInput on _PageTurnAreaState {
  Future<bool> _commitTurn(PageTurnDirection direction) {
    final commit = widget.onPreparedTurn, frames = _fold;
    if (commit != null && frames?.preparedTarget != null) {
      return commit(frames!.current, frames.target);
    }
    return widget.onTurn(_readingDirection(direction));
  }

  /// 按距离判定翻页时，需要拖开阅读视窗宽度的 1/4。
  static const double _commitFraction = 0.25;

  /// 甩动判定速度（像素/秒）。
  static const double _flingVelocity = 420;

  // 只在已有画面的动画交接期接受接续动作。等待数据和排版时不累计点击。
  bool get _canContinueAnimation =>
      _controller.isAnimating &&
      (_fold != null ||
          _neighbour != null ||
          _direction != null && _adjacentWidget(_direction!) != null);

  String? _inputBlockReason() {
    if (_finishingInput) return 'finishing';
    if (_committing) return 'committing';
    if (_controller.isAnimating) return 'animating';
    if (!(widget.inputAllowed?.call() ?? true)) return 'pageNotReady';
    return null;
  }

  String get _traceInput =>
      'pointer=$_pointer active=${_responseTrace.active} mode=${widget.traceLabel} '
      'turn=${widget.turnId} effect=${widget.effect.name} ignore=$_ignorePointer '
      'accepted=$_dragAccepted busy=$_finishingInput/$_committing token=$_foldToken';

  void _tracePointer(PointerEvent event) {
    if (!turnTraceEnabled) return;
    traceTurnSample('raw-${event.pointer}', [
      event.runtimeType.toString(),
      event.timeStamp.inMicroseconds,
      event.position.dx,
      event.position.dy,
      event.localPosition.dx,
      event.localPosition.dy,
      event.delta.dx,
      event.delta.dy,
    ]);
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      traceTurnFlush('raw-${event.pointer}');
      traceTurnFlush('drag-${event.pointer}');
      traceTurn(
        'pointer end $_traceInput cancelled=${event is PointerCancelEvent}',
      );
    }
  }

  bool _olderDragSample(Duration? time) {
    final previous = _dragSampleTime;
    // 首帧前后采样可能从系统日期切换到设备运行时间。只认短暂倒序，
    // 跨时钟的大幅跳变按新时间继续，同一时刻也可能有多个有效移动。
    return previous != null &&
        time != null &&
        time < previous &&
        previous - time < const Duration(seconds: 1);
  }

  DragUpdateDetails? _orderedDragUpdate(DragUpdateDetails details) {
    final time = details.sourceTimeStamp;
    if (_olderDragSample(time)) {
      // 旧位置不参与显示或松手方向判定。但下一笔增量从旧位置算起，
      // 必须合并回去，才能从上次实际显示的位置跟到当前手指。
      _skippedDragDelta += details.delta.dx;
      return null;
    }
    _dragSampleTime = time;
    if (_skippedDragDelta == 0) return details;
    final dx = details.delta.dx + _skippedDragDelta;
    _skippedDragDelta = 0;
    return DragUpdateDetails(
      sourceTimeStamp: time,
      delta: Offset(dx, 0),
      primaryDelta: dx,
      globalPosition: details.globalPosition,
      localPosition: details.localPosition,
      kind: details.kind,
    );
  }

  Widget _buildInput(double width, double height) => Listener(
    onPointerDown: (event) {
      _tracePointer(event);
      // 按下时的位置也是已收到的采样点。第一笔移动也可能是更早的位置。
      _dragSampleTime = widget.orderDragSamples ? event.timeStamp : null;
      _skippedDragDelta = 0;
      final blockReason = _inputBlockReason();
      final inkPress = widget.effect == PageTurnEffect.inkWash
          ? event.localPosition
          : null;
      if (_followingPointer case final following?) {
        // 同时按下第二根手指不能把暂存的翻页变成缩放后的补翻。
        _cancelFollowingPointer(following);
        _ignorePointer = true;
        return;
      }
      if (_canContinueAnimation &&
          blockReason != null &&
          blockReason != 'pageNotReady' &&
          event.buttons == kPrimaryButton &&
          _rapidEnabled &&
          _cadence != null &&
          (widget.inputAllowed?.call() ?? true)) {
        _followingPointer = _TurnFollowUp(
          event.pointer,
          pressPosition: inkPress,
        );
        return;
      }
      _pointer = event.pointer;
      _inkPointerDown = inkPress;
      _inkDragPosition = null;
      _responseTrace.begin(event.pointer, event.timeStamp);
      _ignorePointer = blockReason != null;
      _observePointerDown(event.pointer, blockReason);
      _logPointerDown(event);
      _stallEvent('pointer.down', {
        'pointer': event.pointer,
        'blockReason': blockReason,
      });
      traceTurn('down $_traceInput animating=${_controller.isAnimating}');
      if (_ignorePointer) {
        readerPerf('${widget.traceLabel}.${widget.effect.name}.ignored', 0);
        return;
      }
      _gestureIsFast = _rapidEnabled && _cadence != null;
      _gestureIsFollowUp = false;
      _pointerCancelled = false;
      _fontPointer = event.pointer;
      _fontActivity(_fontInputOwner, true);
      if (_needsDragFrames) _dragFrames.motion();
      _responseTrace.activate(_pointer);
      widget.onInteractionStart?.call();
    },
    onPointerMove: (event) {
      // 横向识别器在越过阈值的第一帧会抹掉纵向位移，烧口仍按真实触点计算。
      if (widget.effect == PageTurnEffect.inkWash &&
          !_olderDragSample(event.timeStamp)) {
        if (_followingPointer case final next?
            when next.pointer == event.pointer) {
          next.inkPosition = event.localPosition;
        } else if (_pointer == event.pointer) {
          _inkDragPosition = event.localPosition;
        }
      }
      if (!_ignorePointer && _needsDragFrames) _dragFrames.motion();
      _responseTrace.move(event.pointer, event.timeStamp);
      _tracePointer(event);
    },
    onPointerUp: (event) {
      if (_followingPointer case final following?
          when following.pointer == event.pointer) {
        // 手势可能已被长按或书签拿走。等这一轮手势回调执行后再清理。
        scheduleMicrotask(() {
          if (identical(_followingPointer, following)) {
            _cancelFollowingPointer(following);
          }
        });
        return;
      }
      _dragFrames.stop();
      _endFontPointer(event.pointer);
      _tracePointer(event);
      _stallEvent('pointer.up', {'pointer': event.pointer});
    },
    onPointerCancel: (event) {
      if (_followingPointer case final following?
          when following.pointer == event.pointer) {
        _cancelFollowingPointer(following);
        _ignorePointer = true;
        return;
      }
      _dragFrames.stop();
      _endFontPointer(event.pointer);
      _tracePointer(event);
      _stallEvent('pointer.cancel', {'pointer': event.pointer});
      if (!_ignorePointer) _pointerCancelled = true;
    },
    child: ReaderDragDetector(
      onTapUp: (details) {
        _stallEvent('gesture.tap');
        // 网络等待时只响应中央菜单。按下时还不能翻页的手势不会在稍后重放。
        if (_ignorePointer && _followingPointer == null) {
          if (_tapDirection(details.localPosition.dx, width) == null) {
            widget.onCenterTap();
          }
          return;
        }
        if (_followingPointer case final following?) {
          _followingPointer = null;
          final direction = _tapDirection(details.localPosition.dx, width);
          if (direction != null) {
            // 快速回翻时，空闲预读的方向通常正好相反。利用当前动画剩下的
            // 时间加载再上一页，避免交接以后才开始解压。仍按原顺序确认页面。
            if (_controller.isAnimating && direction == _direction) {
              widget.onRepeatTap?.call(_readingDirection(direction));
            }
            following.tap = details;
            _rememberTurnInput();
            _offerFollowUp(following, released: true);
          }
          return;
        }
        if (!_ignorePointer) _turnLog?.event('gesture.tap');
        if (!_ignorePointer) {
          final fast = _gestureIsFast;
          final pressPosition = _inkPointerDown;
          _finishInput(
            () => _onTapUp(
              details,
              width,
              fast: fast,
              pressPosition: pressPosition,
            ),
          );
        }
      },
      onHorizontalDragStart: !widget.dragEnabled
          ? null
          : (details) {
              _stallEvent('gesture.drag.start');
              if (_followingPointer case final following?) {
                following.start = details;
                return;
              }
              if (!_ignorePointer) {
                _turnLog?.operationActive = true;
                _turnLog?.event('gesture.drag');
              }
              _responseTrace.recognized(_pointer);
              traceTurn('recognizer start $_traceInput');
              if (!_ignorePointer) _onDragStart(details);
            },
      onHorizontalDragUpdate: !widget.dragEnabled
          ? null
          : (update) {
              final details = widget.orderDragSamples
                  ? _orderedDragUpdate(update)
                  : update;
              if (details == null) return;
              if (_followingPointer case final following?) {
                following.move(details);
                if (following.direction.forward != null) {
                  _offerFollowUp(following, released: false);
                }
                return;
              }
              if (!_ignorePointer) _logDrag(details);
              if (turnTraceEnabled) {
                traceTurnSample('drag-$_pointer', [
                  details.sourceTimeStamp?.inMicroseconds,
                  details.localPosition.dx,
                  details.localPosition.dy,
                  details.delta.dx,
                  details.delta.dy,
                  _ignorePointer,
                  _dragAccepted,
                ]);
              }
              if (!_ignorePointer) _onDragUpdate(details, width);
            },
      onHorizontalDragEnd: !widget.dragEnabled
          ? null
          : (details) {
              _stallEvent('gesture.drag.end');
              if (_followingPointer case final following?) {
                _followingPointer = null;
                final forward = following.direction.forward;
                final committed =
                    forward != null &&
                    (widget.requireDragDistance
                        ? following.distance.abs() > width * _commitFraction
                        : following.direction.release == (forward ? -1 : 1));
                if (committed) {
                  following.end = details;
                  _rememberTurnInput();
                  _offerFollowUp(following, released: true);
                } else {
                  _cancelFollowingPointer(following);
                }
                return;
              }
              traceTurnFlush('drag-$_pointer');
              traceTurn('recognizer end $_traceInput distance=$_dragged');
              if (!_ignorePointer && _dragAccepted) {
                _finishInput(() => _onDragEnd(details, width));
              }
            },
      onHorizontalDragCancel: !widget.dragEnabled
          ? null
          : () {
              _stallEvent('gesture.drag.cancel');
              if (_followingPointer case final following?) {
                // 拖动识别器会先输给点按，只有已经成立的拖动才取消整次触摸。
                if (following.start != null) _cancelFollowingPointer(following);
                return;
              }
              traceTurnFlush('drag-$_pointer');
              traceTurn('recognizer cancel $_traceInput');
              if (!_ignorePointer && _dragAccepted) {
                _finishInput(() => _onDragCancel(width));
              }
            },
      child: ClipRect(
        child: ValueListenableBuilder<int>(
          valueListenable: _motion,
          builder: (context, value, child) =>
              _paperStack(context, Size(width, height)),
        ),
      ),
    ),
  );

  PageTurnDirection? _tapDirection(double x, double width) {
    if (x < width * GtReadingTapZones.previousEdge) {
      return !widget.reverseReading && widget.leftTapNextPage
          ? PageTurnDirection.forward
          : PageTurnDirection.backward;
    }
    return x > width * GtReadingTapZones.nextEdge
        ? PageTurnDirection.forward
        : null;
  }

  Future<void> _onTapUp(
    TapUpDetails details,
    double width, {
    bool fast = false,
    bool followUp = false,
    Offset? pressPosition,
  }) async {
    if (_committing || _controller.isAnimating) return;
    final token = _foldToken;
    if (await _tracePageStep(
          'tap hit-test',
          () async =>
              await widget.onTapIntercept?.call(details.localPosition) ?? false,
        ) ||
        !mounted) {
      return;
    }
    if (token != _foldToken || _committing || _controller.isAnimating) return;
    if (followUp && !_rapidEnabled) return;
    final direction = _tapDirection(details.localPosition.dx, width);
    if (direction != null) {
      if (widget.canTurnToward?.call(_readingDirection(direction)) == false) {
        return;
      }
      if (!followUp && (widget.inputAllowed?.call() ?? true)) {
        _rememberTurnInput();
      }
      await _tapTurn(
        direction,
        position: pressPosition ?? details.localPosition,
        fast: fast,
      );
    } else {
      widget.onCenterTap();
    }
  }

  /// 点按使用与拖动相同的准备、动画和提交顺序。
  Future<void> _tapTurn(
    PageTurnDirection direction, {
    Offset? position,
    bool fast = false,
  }) async {
    if (_committing || !(widget.inputAllowed?.call() ?? true)) return;
    final size = context.size!;
    final backward = direction == PageTurnDirection.backward;
    _onDragStart(
      DragStartDetails(
        localPosition:
            position ??
            (widget.effect == PageTurnEffect.inkWash
                ? Offset(size.width * (backward ? .25 : .75), size.height / 2)
                : Offset(backward ? 0 : size.width, size.height / 2)),
      ),
    );
    _dragAccepted = false;
    _committing = true;
    _direction = direction;
    _neighbour = _adjacentWidget(direction);
    if (widget.effect != PageTurnEffect.none) {
      _touchPosition = Offset(
        widget.spread
            ? _foldSize.width
            : backward
            ? -size.width
            : size.width,
        _edgeCurl ? _edgeOriginY! : (_fromTop ? 0 : size.height),
      );
      _foldProgress = 0;
      _settledTouch = true; // 点按已给出完整端点，不再当成手指拖动约束。
      _prepareFold(direction);
      final token = _foldToken;
      await _foldPending;
      if (!mounted || token != _foldToken) return;
      if (_neighbour != null) {
        widget.onSettling?.call(_readingDirection(direction));
        await _tracePageStep(
          'tap animation',
          () => _animateTo(
            backward ? size.width : -size.width,
            tap: true,
            fast: fast,
            cornerTap: widget.effect == PageTurnEffect.curl && !_edgeCurl,
          ),
        );
      }
      if (!mounted || token != _foldToken) return;
    }
    final moved = await _tracePageStep(
      'tap commit',
      () => _commitTurn(direction),
    );
    if (!mounted) return;
    if (!moved) {
      await widget.onGestureFinished?.call();
      if (!mounted) return;
      _updateTurn(() {
        _committing = false;
        _clearFold();
        _neighbour = null;
      });
    }
    // 成功时保留提交状态，等 didUpdateWidget 把目标图片交给静态页再释放。
    // 提前清掉会让含图页重新异步加载，在动画末尾闪回旧页一帧。
  }

  void _onDragStart(DragStartDetails details) {
    // 交接中的手势由接续流程等到落页后再调用这里。
    _dragAccepted = !_committing && !_controller.isAnimating;
    traceTurn('dragStart accepted=$_dragAccepted');
    if (!_dragAccepted) return;
    widget.onManualStart?.call();
    _clearFold();
    _offset = 0;
    if (widget.effect == PageTurnEffect.inkWash) {
      // 已有横拖识别器使用 DragStartBehavior.down，坐标是触摸按下位置。
      _inkCenter = details.localPosition;
    }
    _fromTop = details.localPosition.dy < context.size!.height / 2;
    // 按起手位置固定模式，拖过分区边界时不突然切换形状。
    final height = context.size!.height;
    _edgeCurl =
        details.localPosition.dy >= height / 3 &&
        details.localPosition.dy <= height * 2 / 3;
    _touchPosition = details.localPosition;
    _edgeOriginY = details.localPosition.dy;
    _direction = null;
    _neighbour = null;
    _dragged = 0;
    _dragDirection = _DragTurnDirection();
  }

  void _onDragUpdate(
    DragUpdateDetails details,
    double width, {
    Widget? neighbour,
    _DragTurnDirection? capturedDirection,
  }) {
    if (!_dragAccepted || _committing || _controller.isAnimating) return;
    final delta = details.delta.dx;
    if (capturedDirection == null) {
      _dragDirection.move(delta);
    } else {
      _dragDirection = capturedDirection;
    }
    if (_direction == null) {
      final forward = _dragDirection.forward;
      if (forward == null) return;
      _direction = forward
          ? PageTurnDirection.forward
          : PageTurnDirection.backward;
      // 相邻页可能还没排好：这时不推移画面，手势照常走完，
      // 松手按累计位移与甩动判定是否翻页（章首往回拖不会再没反应）
      _neighbour = neighbour ?? _adjacentWidget(_direction!);
      if (!widget.spread && !forward && widget.effect == PageTurnEffect.curl) {
        // 单页回翻从纸边中部展开。双页由绘制层镜像左页，沿用起手时的书角或纸边。
        _edgeCurl = true;
        _edgeOriginY = context.size!.height / 2;
      }
      _prepareFold(_direction!);
    }
    _dragged += delta;
    final forward = _direction == PageTurnDirection.forward;
    // localPosition 保留实际纵坐标，纯上下移动也更新折角。
    _touchPosition = widget.spread
        ? Offset(
            forward
                ? details.localPosition.dx - width / 2
                : width / 2 - details.localPosition.dx,
            _edgeCurl ? _edgeOriginY! : details.localPosition.dy,
          )
        : !forward && widget.effect == PageTurnEffect.curl
        ? Offset(details.localPosition.dx, _edgeOriginY!)
        : details.localPosition;
    // 回翻覆盖页的右边缘直接跟随触点，不能只累计起手后的位移。
    final shift = widget.effect == PageTurnEffect.cover && !forward
        ? details.localPosition.dx
        : _offset + delta;
    _offset = shift.clamp(forward ? -width : 0, forward ? 0 : width);
    if (_inkCenter case final center?) {
      // 用与起点的直线距离，回拖会缩小半径，改动方向时圆心仍固定。
      _inkRadius =
          ((_inkDragPosition ?? details.localPosition) - center).distance;
    }
    // 双页书角可以拖过书沟直到对侧。中部卷边仍沿用固定起手高度的约束。
    if (widget.spread && !_followsSpreadCorner && _touchPosition != null) {
      final leaf = _foldSize;
      final corner = Offset(
        leaf.width,
        _edgeCurl
            ? _edgeOriginY!
            : _fromTop
            ? 0
            : leaf.height,
      );
      _touchPosition = PageFold.dragTouch(
        leaf,
        corner,
        _touchPosition!,
        backward: false,
        edgeCurl: _edgeCurl,
      );
    }
    _motion.value++;
  }

  Future<void> _onDragEnd(DragEndDetails details, double width) async {
    if (!_dragAccepted || _committing) {
      traceTurn('drag end skipped $_traceInput');
      return;
    }
    _dragAccepted = false;
    final direction = _direction;
    if (direction == null) {
      traceTurn('drag end skipped reason=no-direction $_traceInput');
      return;
    }
    _committing = true;
    final pendingToken = _foldToken;
    final cancelled = _pointerCancelled;
    final fast = _gestureIsFast;
    if (!cancelled &&
        !_gestureIsFollowUp &&
        (widget.requireDragDistance
            ? _dragged.abs() > width * _commitFraction
            : _dragDirection.release ==
                  (direction == PageTurnDirection.forward ? -1 : 1))) {
      _rememberTurnInput();
    }
    await _tracePageStep(
      'drag wait-fold $_traceInput',
      () async => await _foldPending,
    );
    if (!mounted || pendingToken != _foldToken) {
      traceTurn(
        'drag end discarded token=$pendingToken $_traceInput mounted=$mounted',
      );
      return;
    }
    traceTurn(
      'dragEnd ready $_traceInput fold=${_fold != null} distance=$_dragged cancelled=$cancelled',
    );
    _committing = false;
    final forward = direction == PageTurnDirection.forward;
    final velocity = details.velocity.pixelsPerSecond.dx;
    // 有相邻页时看推移后的位移，没相邻页时看手势累计位移
    final shift =
        _neighbour == null ||
            (widget.effect == PageTurnEffect.cover && !forward)
        ? _dragged
        : _offset;
    // PDF 自由浏览只看松手时拖开的距离。放大后传入的是越过页边的位移。
    final committed =
        !cancelled &&
        (widget.requireDragDistance
            ? shift.abs() > width * _commitFraction
            : widget.effect != PageTurnEffect.none
            ? (_dragDirection.release == (forward ? -1 : 1))
            : forward
            ? (-shift > width * _commitFraction || velocity < -_flingVelocity)
            : (shift > width * _commitFraction || velocity > _flingVelocity));
    if (const bool.fromEnvironment('GT_PROFILE_CAPTURE')) {
      debugPrint(
        'TURN_RELEASE direction=$direction tail=${_dragDirection.tail} '
        'release=${_dragDirection.release} distance=$_dragged velocity=$velocity '
        'cancelled=$cancelled commit=$committed',
      );
    }

    traceTurn(
      'decision $_traceInput direction=$direction commit=$committed velocity=$velocity release=${_dragDirection.release} shift=$shift width=$width',
    );
    if (widget.effect == PageTurnEffect.none || _neighbour == null) {
      // 没有可推移的相邻页：不做过渡动画，直接提交（翻页后的排版结果上屏）
      _direction = null;
      _dragged = 0;
      if (committed) await _tapTurn(direction, fast: fast);
      return;
    }

    if (!committed) {
      _committing = true;
      final token = _foldToken;
      await _foldPending;
      if (!mounted || token != _foldToken) return;
      await _animateTo(0);
      if (!mounted) return;
      await widget.onGestureFinished?.call();
      if (!mounted) return;
      _updateTurn(() {
        _committing = false;
        _clearFold();

        _direction = null;
        _neighbour = null;
      });
      return;
    }

    _committing = true;
    final token = _foldToken;
    await _foldPending;
    if (!mounted || token != _foldToken) return;
    widget.onSettling?.call(_readingDirection(direction));
    await _animateTo(forward ? -width : width, fast: fast);
    if (!mounted || token != _foldToken) return;
    final moved = await _tracePageStep(
      'drag commit $_traceInput',
      () => _commitTurn(direction),
    );
    traceTurn('drag commit-result moved=$moved $_traceInput');
    // 目录／搜索跳转或提交期间的重建可能已清掉本次折页；旧手势不能再回弹。
    if (!mounted || token != _foldToken) return;
    if (!moved) {
      // 到边界了：弹回原位
      _committing = false;
      await _animateTo(0);
      if (!mounted) return;
      await widget.onGestureFinished?.call();
      if (!mounted) return;
      _updateTurn(() {
        _clearFold();

        _direction = null;
        _neighbour = null;
      });
    }
    // 翻页成功时等 didUpdateWidget 检测到 turnId 变化再复位
  }

  Future<void> _onDragCancel(double width) async {
    if (!_dragAccepted || _direction == null || _committing) return;
    _dragAccepted = false;
    _committing = true;
    _dragged = 0;
    final token = _foldToken;
    await _foldPending;
    if (!mounted || token != _foldToken) return;
    await _animateTo(0);
    if (!mounted) return;
    await widget.onGestureFinished?.call();
    if (!mounted) return;
    _updateTurn(() {
      _committing = false;
      _clearFold();

      _direction = null;
      _neighbour = null;
    });
  }
}
