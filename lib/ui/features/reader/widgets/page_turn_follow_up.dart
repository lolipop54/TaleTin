part of 'page_turn_area.dart';

const _rapidTurnDuration = Duration(milliseconds: 120);
const _followUpLifetime = Duration(milliseconds: 180);

/// 同一套方向判定也用于上一页落稳前收到的移动，不把反向拖回当成下一页。
class _DragTurnDirection {
  bool? forward;
  double tail = 0;
  double release = 0;

  void move(double delta) {
    if (delta == 0) return;
    forward ??= delta < 0;
    tail = tail.sign == delta.sign ? tail + delta : delta;
    if (release == 0 || tail.abs() >= kTouchSlop) release = tail.sign;
  }
}

/// 只记住一次输入的起点、当前位移和最后一段方向。连续移动不累积事件列表。
class _TurnFollowUp {
  _TurnFollowUp(this.pointer, {this.pressPosition}) : step = null;
  _TurnFollowUp.step(PageTurnDirection direction)
    : pointer = null,
      pressPosition = null,
      step = (
        direction: direction,
        done: Completer<void>(),
        zone: Zone.current,
      );

  final int? pointer;
  final Offset? pressPosition;
  Offset? inkPosition;
  final ({PageTurnDirection direction, Completer<void> done, Zone zone})? step;
  final direction = _DragTurnDirection();
  TapUpDetails? tap;
  DragStartDetails? start;
  DragUpdateDetails? lastMove;
  DragEndDetails? end;
  double distance = 0;

  void move(DragUpdateDetails details) {
    lastMove = details;
    distance += details.delta.dx;
    direction.move(details.delta.dx);
  }
}

extension _PageTurnFollowUp on _PageTurnAreaState {
  bool get _rapidEnabled =>
      widget.animationDurationMs != null &&
      (widget.effect == PageTurnEffect.slide ||
          widget.effect == PageTurnEffect.cover ||
          widget.effect == PageTurnEffect.curl ||
          widget.effect == PageTurnEffect.inkWash) &&
      (widget.fastTurnAllowed?.call() ?? true);

  void _rememberTurnInput() {
    if (!_rapidEnabled) return;
    _cadence?.cancel();
    _cadence = Timer(readerRapidTurnInterval, () => _cadence = null);
  }

  void _clearFollowUps() {
    _cadence?.cancel();
    _cadence = null;
    _followingPointer = null;
    _discardPendingFollowUp();
  }

  void _discardPendingFollowUp() {
    _followUpExpiry?.cancel();
    _followUpExpiry = null;
    _pendingFollowUp?.step?.done.complete();
    _pendingFollowUp = null;
  }

  Future<void> _onStepTurn(PageTurnDirection direction) async {
    final fast = _rapidEnabled && _cadence != null;
    final allowed =
        !_dragAccepted &&
        (widget.inputAllowed?.call() ?? true) &&
        (widget.canTurnToward?.call(_readingDirection(direction)) ?? true);
    final reason = _inputBlockReason();
    final queued = _canContinueAnimation && allowed && reason != null && fast;
    if (ReaderTurnStateDiagnostics.tracingWheel) {
      ReaderTurnStateDiagnostics.record(
        queued
            ? 'wheel.queued'
            : allowed && reason == null
            ? 'wheel.turnStart'
            : 'wheel.rejected',
        {
          'blockReason': allowed ? reason : 'inputDisabled',
          'direction': direction.name,
        },
      );
    }
    if (!allowed || (reason != null && !queued)) return;
    _rememberTurnInput();
    if (queued) {
      final input = _TurnFollowUp.step(direction);
      _offerFollowUp(input, released: true);
      await input.step!.done.future;
      return;
    }
    await _finishInput(() => _tapTurn(direction, fast: fast));
  }

  void _offerFollowUp(_TurnFollowUp input, {required bool released}) {
    if (!_rapidEnabled) {
      input.step?.done.complete();
      return;
    }
    // 拖动过程会多次更新同一个输入。键盘或滚轮请求被替换时结束等待。
    if (!identical(_pendingFollowUp, input)) {
      _discardPendingFollowUp();
      _pendingFollowUp = input;
      // 先登记这一次拖动，异步准备随时可检查它是否仍有效。不在这里提交位置。
      final forward = input.direction.forward;
      final landing = _fold?.preparedTarget;
      if (input.start != null &&
          forward != null &&
          landing != null &&
          _controller.isAnimating) {
        final direction = forward
            ? PageTurnDirection.forward
            : PageTurnDirection.backward;
        widget.onNextDrag?.call(
          landing,
          _readingDirection(direction),
          () =>
              mounted &&
              identical(_pendingFollowUp, input) &&
              input.direction.release == (forward ? -1 : 1),
        );
      }
    }
    _followUpExpiry?.cancel();
    // 按键和滚轮最多等一个连续输入间隔，给 PDF 保存位置和确认落页留出时间。
    final lifetime = input.step == null
        ? _followUpLifetime
        : readerRapidTurnInterval;
    _followUpExpiry = released
        ? Timer(lifetime, () {
            if (identical(_pendingFollowUp, input)) _discardPendingFollowUp();
          })
        : null;
    _shortenTurn?.call();
    _resumeFollowUp();
  }

  void _resumeFollowUp() {
    final input = _pendingFollowUp;
    if (input == null || _inputBlockReason() != null) return;
    _pendingFollowUp = null;
    _followUpExpiry?.cancel();
    _followUpExpiry = null;
    if (!_rapidEnabled) {
      input.step?.done.complete();
      return;
    }
    if (input.step case final step?) {
      // PDF 自由视图翻页后视窗边缘可能改变，接着翻前按新页重新判断。
      if (widget.canTurnToward?.call(_readingDirection(step.direction)) ==
          false) {
        step.done.complete();
      } else {
        // 后续动作沿用自己收到滚轮信号时的诊断编号。
        step.done.complete(
          step.zone.run(
            () => _finishInput(() => _tapTurn(step.direction, fast: true)),
          ),
        );
      }
      return;
    }
    final width = context.size!.width;
    final tap = input.tap;
    if (tap != null) {
      unawaited(
        _finishInput(
          () => _onTapUp(
            tap,
            width,
            fast: true,
            followUp: true,
            pressPosition: input.pressPosition,
          ),
        ),
      );
      return;
    }

    final start = input.start!;
    final move = input.lastMove!, pointer = input.pointer!;
    _pointer = pointer;
    _inkDragPosition = input.inkPosition;
    _pointerCancelled = false;
    _ignorePointer = false;
    _gestureIsFast = true;
    _gestureIsFollowUp = input.end != null;
    if (identical(_followingPointer, input)) _followingPointer = null;
    if (input.end == null) {
      _fontPointer = pointer;
      _fontActivity(_fontInputOwner, true);
      if (_needsDragFrames) _dragFrames.motion();
      widget.onInteractionStart?.call();
    }
    _onDragStart(start);
    _onDragUpdate(
      DragUpdateDetails(
        delta: Offset(input.distance, 0),
        primaryDelta: input.distance,
        globalPosition: move.globalPosition,
        localPosition: move.localPosition,
      ),
      width,
      capturedDirection: input.direction,
    );
    if (input.end case final end?) {
      unawaited(_finishInput(() => _onDragEnd(end, width)));
    }
  }

  void _cancelFollowingPointer(_TurnFollowUp input) {
    if (identical(_followingPointer, input)) _followingPointer = null;
    if (identical(_pendingFollowUp, input)) _discardPendingFollowUp();
  }
}
