import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/source_book_providers.dart';
import '../../../../app/router/reader_route_page.dart';
import '../../../core/widgets/book_loading.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../../core/diagnostics/reader_work_trace.dart';
import 'reader_leave.dart';

import 'package:go_router/go_router.dart';

import 'dart:async';

import '../../../../app/di/reading_inputs.dart';
import '../../../../app/router/app_router.dart';
import '../../../../domain/services/content_session.dart';
import '../view_models/reader_session_view_model.dart';

/// 进入阅读路由时显式准备来源。完整提交后才创建阅读会话，重建界面不重导入。
class SourceBookOpening extends ConsumerStatefulWidget {
  const SourceBookOpening({
    super.key,
    required this.bookId,
    required this.child,
  });
  final String bookId;
  final Widget child;
  @visibleForTesting
  static bool prepared(BuildContext context) =>
      context is StatefulElement &&
      context.state is _SourceBookOpeningState &&
      (context.state as _SourceBookOpeningState)._ready;
  @override
  ConsumerState<SourceBookOpening> createState() => _SourceBookOpeningState();
}

class _SourceBookOpeningState extends ConsumerState<SourceBookOpening> {
  bool _ready = false;
  ContentLease? _lease;
  bool _waiting = false;
  final _actions = <OpeningAction>[];
  bool _cancellable = false, _leaving = false;
  @override
  void dispose() {
    unawaited(_lease?.release());
    super.dispose();
  }

  void _invalidate(OpeningFailure failure) {
    if (!mounted) return;
    final lease = _lease;
    _lease = null;
    setState(() {
      _ready = false;
      _error = failure;
    });
    unawaited(lease?.release());
  }

  Object? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    if (_error != null) {
      setState(() {
        _error = null;
        _actions.clear();
        _cancellable = false;
      });
    }
    try {
      final book = await traceReaderWork(
        'reader.prepare-source',
        () => ref.read(prepareSourceReadingProvider)(widget.bookId),
        {'bookId': widget.bookId},
      );
      BookOpeningTrace.mark(widget.bookId, 'source_prepared');
      if (!mounted) return;
      final lease = await attachBookInput(
        ref,
        book,
        extra: () => GoRouterState.of(context).extra,
        waiting: () {
          if (mounted) setState(() => _waiting = true);
        },
        retained: (handle) => _lease = handle,
        invalidated: _invalidate,
        alternatives: (action) {
          if (!mounted || _leaving) return;
          setState(() {
            _cancellable = true;
            if (action == null) {
              _actions.clear();
            } else {
              _actions.add(action);
            }
          });
        },
        redirect: (id, target) {
          // 切换途中不能替换读者新打开的其他页面。
          if (!mounted ||
              _leaving ||
              ModalRoute.of(context)?.isCurrent != true) {
            return false;
          }
          context.pushReplacement(AppRoutes.reader(id), extra: target);
          _leaving = true;
          return true;
        },
      );
      if (!mounted || _leaving) {
        await lease?.release();
        return;
      }
      _lease = lease;
      if (lease != null) ref.invalidate(bookTocProvider(widget.bookId));
      setState(() => _ready = true);
    } on OpeningFailure catch (e) {
      if (mounted && !_leaving) setState(() => _error = e);
    } catch (error, appStack) {
      AppErrors.report(error, appStack, operation: '打开书籍失败');
      BookOpeningTrace.finish(widget.bookId, status: 'prepare_failed');
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    if (_error != null || _waiting) {
      final onReady = ReaderPageReady.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) onReady?.call();
      });
    }
    final failure = _error;
    final problem = failure is OpeningFailure ? failure : null;
    final download = problem?.download;
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Center(
        child: failure == null && !_waiting
            ? const BookLoading()
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (failure == null)
                    const BookLoading()
                  else ...[
                    Text(problem?.message ?? '书籍准备失败'),
                    const SizedBox(height: 16),
                    if (download != null)
                      GtButton.filled(
                        onPressed: () => context.pop(download),
                        child: const Text('下载到本地'),
                      )
                    else
                      GtButton.filled(
                        onPressed: _prepare,
                        child: const Text('重试'),
                      ),
                  ],
                  if (failure == null)
                    for (final action in _actions) ...[
                      const SizedBox(height: 12),
                      GtButton.filled(
                        onPressed: action.select,
                        child: Text(action.label),
                      ),
                    ],
                  const SizedBox(height: 12),
                  GtButton(
                    onPressed: () {
                      if (_cancellable) {
                        _leaving = true;
                        unawaited(_lease?.release());
                      }
                      leaveReaderPage(context);
                    },
                    child: Text(_cancellable && failure == null ? '取消' : '退出'),
                  ),
                ],
              ),
      ),
    );
  }
}
