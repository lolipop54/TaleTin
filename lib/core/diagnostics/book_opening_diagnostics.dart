import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'app_errors.dart';

/// A normal build keeps timings in memory and writes only slow or failed opens.
/// Book IDs are only used to connect the shelf, route and background work.
abstract final class BookOpeningDiagnostics {
  static final _attempts = <String, BookOpeningAttempt>{};
  static final _zoneKey = Object();
  static const _scopes = {
    'shelf.open.lookup',
    'reader.prepare-source',
    'source.prepare-or-reuse',
    'source.restore-saved-locations',
    'source.wait_pending_import',
    'source.verify_digest',
    'source.reparse',
    'reader.prepare_session',
    'pdf.open_handle',
    'pdf.initialize',
    'pdf.open_document',
    'pdf.prepare_bitmap',
    'pdf.read_page_content',
    'pdf.raster',
    'pdf.bitmap',
    'pdf.initial_viewport',
  };

  static BookOpeningAttempt begin(String bookId, {String? format, int? bytes}) {
    final attempt = _attempts.putIfAbsent(
      bookId,
      () => BookOpeningAttempt(write: AppErrors.store.appendBookOpening),
    );
    if (format != null) attempt.identify(format, bytes);
    return attempt;
  }

  static void identify(String bookId, String format, int bytes) =>
      _attempts[bookId]?.identify(format, bytes);

  static void mark(String bookId, String phase) =>
      _attempts[bookId]?.mark(phase);

  static void readingLocation(
    String bookId, {
    required int ordinal,
    required int count,
    required String mode,
    required bool scrolling,
  }) => _attempts[bookId]?.readingLocation(ordinal, count, mode, scrolling);

  /// 只包住这次开书已有的工作。平常翻页和后台预读直接执行原操作。
  static Future<T> measure<T>(
    String bookId,
    String stage,
    Future<T> Function() action, {
    bool Function(Object)? isFailure,
  }) =>
      _attempts[bookId]?.measure(stage, action, isFailure: isFailure) ??
      action();

  static bool owns(String bookId, BookOpeningAttempt attempt) =>
      identical(_attempts[bookId], attempt);

  // 分页器把错误交给页面显示，applyViewport 的 Future 会正常返回。
  static void markLayoutFailure(String bookId) =>
      _attempts[bookId]?._failedStage ??= 'reader.layout_pages';

  static BookOpeningAttempt? forWork(String scope, Object? bookId) {
    if (_attempts.isEmpty || !_scopes.contains(scope)) return null;
    // A nested render/source call may have no book ID. Inherit only the scope
    // of the call that is actually preparing this opening.
    return bookId is String
        ? _attempts[bookId]
        : Zone.current[_zoneKey] as BookOpeningAttempt?;
  }

  static void finish(String bookId, String status) =>
      _attempts.remove(bookId)?.finish(status);
}

class BookOpeningAttempt {
  BookOpeningAttempt({
    required this.write,
    this.threshold = const Duration(seconds: 2),
  }) {
    _timer = Timer(threshold, () {
      _recordedWait = true;
      _record('waiting');
    });
  }

  final Future<void> Function(Map<String, Object?>) write;
  final Duration threshold;
  final _startedAt = DateTime.now();
  final _clock = Stopwatch()..start();
  final _phases = <String, int>{};
  final _longest = <String, int>{};
  final _pending = <Object, (String, int)>{};
  late final Timer _timer;
  int? _bytes, _ordinal, _count;
  String? _format, _mode, _failedStage;
  bool? _scrolling;
  bool _finished = false;
  bool _recordedWait = false;

  void identify(String format, int? bytes) {
    _format = format;
    _bytes = bytes;
  }

  void mark(String phase) =>
      _phases.putIfAbsent(phase, () => _clock.elapsedMilliseconds);

  void readingLocation(int ordinal, int count, String mode, bool scrolling) {
    _ordinal = ordinal;
    _count = count;
    _mode = mode;
    _scrolling = scrolling;
  }

  Future<T> measure<T>(
    String stage,
    Future<T> Function() action, {
    bool Function(Object)? isFailure,
  }) async {
    if (_finished) return action();
    final token = Object();
    final start = _clock.elapsedMilliseconds;
    _pending[token] = (stage, start);
    try {
      // 文本排版和来源检查都有书籍编号。只有 PDF 引擎内不带编号的调用需要继承本次计时。
      if (_format != null && _format != 'pdf') return await action();
      return await runZoned(
        action,
        zoneValues: {BookOpeningDiagnostics._zoneKey: this},
      );
    } catch (error) {
      // Preserve the innermost failed step and let the original handler run.
      if (isFailure?.call(error) ?? true) _failedStage ??= stage;
      rethrow;
    } finally {
      _longest.update(
        stage,
        (old) => math.max(old, _clock.elapsedMilliseconds - start),
        ifAbsent: () => _clock.elapsedMilliseconds - start,
      );
      _pending.remove(token);
    }
  }

  void finish(String status) {
    if (_finished) return;
    _finished = true;
    _timer.cancel();
    if (_recordedWait ||
        _clock.elapsed >= threshold ||
        _failedStage != null ||
        status == 'prepare_failed') {
      _record(status == 'ok' && _failedStage != null ? 'failed' : status);
    }
  }

  void _record(String status) {
    final elapsed = _clock.elapsedMilliseconds;
    final longestMs = {..._longest};
    final pendingMs = <String, int>{};
    for (final (stage, start) in _pending.values) {
      final age = elapsed - start;
      pendingMs.update(stage, (old) => math.max(old, age), ifAbsent: () => age);
    }
    // 首屏总等待跨越会话、布局与绘制回调。子步骤在下方单独列出，结束点在加载动画之前。
    final session = _phases['session_ready'];
    if (_format != 'pdf' && session != null) {
      final ready = _phases['first_frame_ready'];
      if (ready == null) {
        pendingMs['reader.prepare_first_screen'] = elapsed - session;
      } else {
        longestMs['reader.prepare_first_screen'] = ready - session;
      }
    }
    unawaited(
      write({
        'kind': _format == 'pdf' ? 'pdfOpening' : 'bookOpening',
        'format': _format ?? 'unknown',
        'time': _startedAt.toIso8601String(),
        'status': status,
        'elapsedMs': elapsed,
        'bytes': _bytes,
        if (_format == 'pdf') ...{
          'page': _ordinal,
          'pageCount': _count,
        } else ...{
          'chapter': _ordinal,
          'chapterCount': _count,
        },
        'mode': _mode,
        'scrolling': _scrolling,
        'milestonesMs': {..._phases},
        'longestStageMs': longestMs,
        'pendingStageMs': pendingMs,
        if (_failedStage != null) 'failedStage': _failedStage,
      }).catchError((Object _) {
        developer.log('开书诊断写入失败', name: 'TaleTin.diagnostics');
      }),
    );
  }
}
