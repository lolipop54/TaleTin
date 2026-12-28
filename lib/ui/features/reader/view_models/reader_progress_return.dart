import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../core/diagnostics/reader_work_trace.dart';
import '../../../../domain/models/annotation.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/repositories/chapter_content_repository.dart';
import 'automatic_reading.dart';
import 'book_search_navigation.dart';
import 'original_layout_controller.dart';
import 'reader_session_view_model.dart';
import 'reader_view_model.dart';

typedef ReaderReturnPoint = ({Locator anchor, Object source, Object? version});

class ReaderProgressReturnState {
  const ReaderProgressReturnState({
    this.saved,
    this.busy = false,
    this.fromSlider = false,
  });
  final ReaderReturnPoint? saved;
  Locator? get origin => saved?.anchor;
  final bool busy, fromSlider;
}

final readerProgressReturnProvider = NotifierProvider.autoDispose
    .family<ReaderProgressReturn, ReaderProgressReturnState, String>(
      ReaderProgressReturn.new,
    );

/// 只记最近一次目录／书签／笔记跳转前的正文锚点，不写入书库。
class ReaderProgressReturn extends Notifier<ReaderProgressReturnState> {
  ReaderProgressReturn(this.bookId);
  final String bookId;
  int _seekVersion = 0;

  /// 阅读层先把完整旧页盖住；位置请求必须在遮盖真正上屏后再执行。
  Future<void> Function()? prepareJumpCover;
  Future<void> Function()? finishJumpCover;
  Future<void> Function()? finishImmediateJumpCover;

  ReaderReturnPoint? _captureOrigin() {
    final session = ref.read(readerSessionProvider(bookId)).value;
    final anchor = session?.currentAnchor;
    if (session == null || anchor == null) return null;
    // 补齐目录会替换 Book，但不会更换正文会话和文件版本。没有增量会话时，
    // 继续用本次打开的 Book 区分刷新前后的正文，同一路径也可能已换书。
    final input = ref.read(chapterContentRepositoryProvider).session(bookId);
    return (
      anchor: anchor,
      source: input ?? session.book,
      version: input?.current.version,
    );
  }

  /// 上下章只改变位置，不创建“返回原进度”，但仍等待完整交接。
  Future<void> transition(Future<void> Function() action) async {
    if (state.busy) return;
    final previous = state;
    state = ReaderProgressReturnState(
      saved: previous.saved,
      fromSlider: previous.fromSlider,
      busy: true,
    );
    try {
      await prepareJumpCover?.call();
      await action();
    } finally {
      if (ref.mounted) {
        state = previous;
        await finishJumpCover?.call();
      }
    }
  }

  @override
  ReaderProgressReturnState build() => const ReaderProgressReturnState();

  /// 一次打开控制面板期间只记第一次调整前的位置。
  void beginSlider() {
    if (state.fromSlider || state.busy) return;
    state = ReaderProgressReturnState(
      fromSlider: true,
      saved: _captureOrigin(),
    );
  }

  Future<void> seek(Future<void> Function() action) async {
    final version = ++_seekVersion;
    final trace = !readerWorkTraceEnabled
        ? null
        : ReaderWorkTrace.start('reader.progress.transition', {
            'bookId': bookId,
            'request': version,
          });
    var status = 'incomplete';
    beginSlider();
    final previous = state;
    state = ReaderProgressReturnState(
      saved: previous.saved,
      fromSlider: true,
      busy: true,
    );
    try {
      await prepareJumpCover?.call();
      trace?.mark('old_page_cover');
      // 截旧页可能比下一次拖动慢；旧调用不得在最后一次选择之后才提交位置。
      if (!ref.mounted || version != _seekVersion) return;
      await action();
      trace?.mark('target_position');
      status = 'ok';
    } finally {
      if (ref.mounted && version == _seekVersion) {
        state = ref.read(readerProvider).controlsVisible
            ? ReaderProgressReturnState(saved: previous.saved, fromSlider: true)
            : const ReaderProgressReturnState();
        await (finishImmediateJumpCover ?? finishJumpCover)?.call();
      }
      trace?.mark('reveal_animation');
      trace?.finish(status: version == _seekVersion ? status : 'superseded');
    }
  }

  void pageChanged() {
    if (!state.fromSlider) dismiss();
  }

  void controlsClosed() {
    if (state.fromSlider) {
      _seekVersion++;
      state = const ReaderProgressReturnState();
    }
  }

  Future<void> jump(Future<void> Function() action) async {
    if (state.busy) return;
    final previous = state;
    final origin = _captureOrigin();
    final trace = ReaderWorkTrace.start('reader.progress.jump');
    var status = 'incomplete';
    state = ReaderProgressReturnState(saved: previous.saved, busy: true);
    try {
      await prepareJumpCover?.call();
      trace?.mark('old_page_cover');
      await action();
      trace?.mark('target_position');
      if (!ref.mounted) return;
      // 普通跳转结束搜索预览，避免两种菜单和旧搜索高亮一起出现。
      ref.read(bookSearchNavigationProvider(bookId).notifier).dismiss();
      state = ReaderProgressReturnState(saved: origin);
      await finishJumpCover?.call();
      trace?.mark('reveal');
      status = 'ok';
    } catch (_) {
      if (ref.mounted) state = previous;
      rethrow;
    } finally {
      trace?.finish(status: status);
    }
  }

  Future<void> returnToOrigin() async {
    final previous = state;
    final saved = previous.saved;
    if (saved == null || previous.busy) return;
    final trace = ReaderWorkTrace.start('reader.progress.return');
    var status = 'incomplete';
    state = ReaderProgressReturnState(
      saved: previous.saved,
      busy: true,
      fromSlider: previous.fromSlider,
    );
    try {
      await ref.read(automaticReadingProvider(bookId).notifier).discard();
      trace?.mark('stop_automatic');
      await prepareJumpCover?.call();
      trace?.mark('old_page_cover');
      final session = ref.read(readerSessionProvider(bookId).notifier);
      if (session.layoutMode.isOriginal) {
        await _returnOriginal(session, saved.anchor);
      } else {
        await _returnSimplified(session, saved);
      }
      trace?.mark('restore_position');
      if (ref.mounted) {
        state = const ReaderProgressReturnState();
        await finishJumpCover?.call();
        trace?.mark('reveal_animation');
        status = 'ok';
      }
    } catch (appError, appStack) {
      AppErrors.report(appError, appStack, operation: '返回阅读位置失败');
      if (!ref.mounted) return;
      state = previous;
      ref.read(readerProvider.notifier).showNotice('无法返回原进度，请重试');
    } finally {
      trace?.finish(status: status);
    }
  }

  Future<void> _returnSimplified(
    ReaderSessionNotifier session,
    ReaderReturnPoint saved,
  ) async {
    final current = ref.read(readerSessionProvider(bookId)).requireValue;
    final input = ref.read(chapterContentRepositoryProvider).session(bookId);
    final snapshot = input?.current;
    if (snapshot?.phase == ContentPhase.invalidated) {
      throw const ReaderFailure('源文件已改变');
    }
    final origin = saved.anchor;
    final sameContent =
        identical(saved.source, input ?? current.book) &&
        saved.version == snapshot?.version &&
        origin.contentVersion == current.book.contentVersion;
    // 纯背景页有章首位置，却没有可供笔记匹配的段落。按阅读位置返回，
    // 章节重新分段由 goToLocator 换算，正文更换后只接受唯一的原文匹配。
    final reader = ref.read(readerProvider.notifier);
    reader.clearSelection();
    await session.goToLocator(
      sameContent ? origin : origin.copyWith(needsRelocation: true),
    );
    if (!ref.mounted) return;
    // 跨章加载失败会记在阅读会话里，不能当成返回成功清掉原位置。
    final landed = ref.read(readerSessionProvider(bookId)).requireValue;
    if (landed.scrolling) {
      await session.waitForScrollPosition();
      if (ref.mounted) await session.persist();
    }
    if (ref.mounted) reader.closePanel();
  }

  // 原书仍通过临时选区确认精确落点，保留旧画面直到目标就绪。
  Future<void> _returnOriginal(ReaderSessionNotifier session, Locator origin) {
    Future<void> jump() => session.goToAnnotation(
      Annotation(
        id: '__progress_return__',
        bookId: bookId,
        kind: AnnotationKind.highlight,
        start: origin,
        end: origin,
        quote: '',
        createdAt: DateTime.utc(1970),
      ),
      persistRelocation: false,
    );
    final hold = session.usesOriginalWebView
        ? ref.read(originalLayoutProvider(bookId)).value?.holdPageDuringJump
        : null;
    return hold == null ? jump() : hold(jump);
  }

  void dismiss() {
    if (!state.busy) state = const ReaderProgressReturnState();
  }
}
