part of 'webdav.dart';

class DavUnavailable extends CloudError {
  DavUnavailable(this.status, this.retryAfter)
    : super('网盘暂时不可用（HTTP $status），请稍后重试');
  final int status;
  final Duration? retryAfter;
  @override
  bool get temporary => true;
}

class _Closed extends CloudError {
  const _Closed() : super('连接已关闭');
}

class _UnsupportedStat extends CloudError {
  const _UnsupportedStat() : super('不支持文件属性查询');
}

bool isTemporaryDavError(Object error) => isTemporaryRemoteError(error);

Duration? _retryAfter(String? value) {
  if (value == null) return null;
  final seconds = int.tryParse(value);
  if (seconds != null) return Duration(seconds: seconds.clamp(0, 86400));
  try {
    final delay = HttpDate.parse(value).difference(DateTime.now());
    return delay.isNegative ? Duration.zero : delay;
  } on FormatException {
    return null;
  }
}

class _WaitingRead {
  _WaitingRead(this.owner, this.priority);
  final DavClient owner;
  final ReadPriority priority;
  final ready = Completer<void>();
}

/// 同一账号的目录、封面、正文共用并发额度。排队时给当前页保留一个位置。
class DavRequests {
  final _waiting = <_WaitingRead>[];
  int _active = 0;
  final _clock = Stopwatch()..start();
  int _resume = 0;
  Timer? _wake;
  final _pending = <String, Future<DavEntry>>{};
  final _recent = <String, (int, DavEntry)>{};

  void _pump() {
    if (_waiting.isEmpty || _wake != null) return;
    final remaining = _resume - _clock.elapsedMilliseconds;
    if (remaining > 0) {
      _wake = Timer(Duration(milliseconds: remaining), () {
        _wake = null;
        _pump();
      });
      return;
    }
    while (_waiting.isNotEmpty && _active < 4) {
      var next = _waiting.first;
      for (final w in _waiting) {
        if (w.priority.index < next.priority.index) next = w;
      }
      if (_active >= 3 && next.priority != ReadPriority.visible) return;
      _waiting.remove(next);
      _active++;
      next.ready.complete();
    }
  }

  void _cancel(DavClient client) {
    _waiting.removeWhere((w) {
      if (w.owner != client) return false;
      w.ready.completeError(const _Closed());
      return true;
    });
    if (_waiting.isEmpty) {
      _wake?.cancel();
      _wake = null;
    }
  }

  Future<T> run<T>(DavClient owner, Future<T> Function() request) async {
    if (owner.embedded) return request();
    for (int retry = 0; ; retry++) {
      if (owner._closed) throw const _Closed();
      if (_resume - _clock.elapsedMilliseconds > 8000) {
        throw DavUnavailable(
          _lastStatus,
          Duration(milliseconds: _resume - _clock.elapsedMilliseconds),
        );
      }
      final job = _WaitingRead(owner, currentReadPriority);
      _waiting.add(job);
      _pump();
      await job.ready.future;
      try {
        if (owner._closed) throw const _Closed();
        return await request();
      } catch (e) {
        if (e == changedFile) _recent.clear();
        if (owner._closed || !isTemporaryDavError(e)) rethrow;
        final http = e is DavUnavailable ? e : null;
        final pause = http?.retryAfter?.inMilliseconds ?? 0;
        final backoff = retry == 0
            ? 250
            : retry == 1
            ? 750
            : 1800;
        final ms = pause > backoff ? pause : backoff;
        final resume = _clock.elapsedMilliseconds + ms;
        if (resume > _resume) {
          _resume = resume;
          _lastStatus = http?.status ?? 503;
        }
        CloudOpeningTrace.mark('dav-backoff', http?.status ?? 0, ms);
        // 长时间限流直接返回，避免用户一直卡在加载页。
        if (ms > 8000) {
          for (final w in _waiting) {
            w.ready.completeError(e);
          }
          _waiting.clear();
          rethrow;
        }
        if (retry >= 2 ||
            job.priority != ReadPriority.visible ||
            e is TimeoutException && retry >= 1) {
          rethrow;
        }
      } finally {
        _active--;
        _pump();
      }
    }
  }

  int _lastStatus = 503;

  Future<DavEntry> stat(DavClient client, String path, String? expected) async {
    final recent = _recent[path];
    // 仅对刚刚验证过且指纹相同的快照复用，强制刷新始终查服务器。
    if (expected != null &&
        recent != null &&
        recent.$2.version == expected &&
        _clock.elapsedMilliseconds - recent.$1 < 1500) {
      return recent.$2;
    }
    final running = _pending[path];
    if (running != null) {
      try {
        return await running;
      } on _Closed {
        if (client._closed) rethrow;
        return stat(client, path, expected);
      }
    }
    final work = client._stat(path).onError((Object error, StackTrace stack) {
      if (client._closed) throw const _Closed();
      Error.throwWithStackTrace(error, stack);
    });
    _pending[path] = work;
    try {
      final file = await work;
      if (expected != null && expected == file.version) {
        if (_recent.length >= 32) _recent.remove(_recent.keys.first);
        _recent[path] = (_clock.elapsedMilliseconds, file);
      } else {
        _recent.remove(path);
      }
      return file;
    } catch (_) {
      _recent.remove(path);
      if (client._closed) throw const _Closed();
      rethrow;
    } finally {
      _pending.remove(path);
    }
  }
}
