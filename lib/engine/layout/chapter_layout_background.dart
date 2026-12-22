part of 'chapter_layout.dart';

/// 当前章未排完的页面和缓存，继续沿用空闲时补排的规则。
extension _LayoutBackground on ChapterLayoutTask {
  Future<void> _pump() async {
    var published = _pages.length;
    var saved = _pages.length;
    var source = _vertical == null ? _source : null;
    try {
      while (_wantBackground &&
          (!_complete || _checkpointLimit != 0) &&
          !isDisposed) {
        final wake = _wake = Completer<void>();
        _timer = Timer(const Duration(milliseconds: 8), () {
          if (!wake.isCompleted) wake.complete();
        });
        await wake.future;
        if (!_wantBackground || isDisposed) break;
        if (LayoutWorkGate.blocked || _foreground > 0) continue;
        if (source != null && !identical(source, _source)) {
          source = _source;
          published = saved = _pages.length;
        }
        final wasComplete = _complete;
        await _serial(() async {
          final batch = Stopwatch()..start();
          if (_checkpointLimit != 0 &&
              _wantBackground &&
              !isDisposed &&
              !LayoutWorkGate.blocked &&
              _foreground == 0 &&
              _source.encodeCheckpointRows(_checkpointLimit, batch)) {
            _publishCheckpoint(_checkpointLimit);
          }
          while (_wantBackground &&
              !_complete &&
              !isDisposed &&
              !LayoutWorkGate.blocked &&
              _foreground == 0 &&
              batch.elapsedMicroseconds < 1500) {
            if (_cacheMore &&
                readCheckpoint != null &&
                _source.needsCachedRows) {
              await _restoreTo(_source.cursor + 1);
            }
            if (LayoutWorkGate.blocked || _foreground > 0 || !_wantBackground) {
              break;
            }
            if (_vertical != null) {
              if (_vertical!.preparingFormulas) break;
              await _verticalStep();
            } else {
              if (_source.waitingForMath != null) break;
              _step();
            }
            if (batch.elapsedMicroseconds >= 1500) break;
          }
        });
        if (!isDisposed &&
            ((!wasComplete && _complete) || _pages.length - published >= 12)) {
          published = _pages.length;
          if (_events.hasListener) _events.add(snapshot);
          if (_complete || _pages.length - saved >= 48) {
            saved = _pages.length;
            _saveCheckpoint();
          }
        }
      }
    } catch (error) {
      // 已显示页面继续有效；下次请求缺失页时明确返回原失败，不能伪报 EOF。
      if (error is! LayoutCancelled) _failure = error;
    } finally {
      _background = false;
      if (_wantBackground && !isDisposed && _failure == null) {
        resumeBackground();
      }
    }
  }
}
