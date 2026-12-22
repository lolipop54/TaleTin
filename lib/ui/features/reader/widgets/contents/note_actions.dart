import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../app/di/app_providers.dart';
import '../../../../../domain/models/annotation.dart';
import '../../../../../data/services/annotation_locator_service.dart';
import '../../../../core/widgets/gt_dialog_action.dart';
import '../../views/reader_view.dart' show NoteEditorPanel;
import '../../view_models/reader_session_view_model.dart';
import '../../view_models/reader_progress_return.dart';
import '../../view_models/original_layout_controller.dart';
import '../../view_models/reader_view_model.dart';

/// 同一列表删除条目后，其余卡片会移位。等确认框退出再写库，
/// 避免弹窗释放读屏焦点和列表重建语义信息撞在同一帧。
Future<bool> confirmEntryRemoval(
  BuildContext context, {
  required String title,
  required String message,
  String action = '删除',
  Key? cancelKey,
  Key? confirmKey,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final dialog = DialogRoute<bool>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    builder: (context) => GtDialog(
      kind: GtDialogKind.delete,
      title: Text(title),
      content: Text(message),
      actions: [
        GtDialogAction(
          key: cancelKey,
          onPressed: () => Navigator.pop(context, false),
          label: '取消',
        ),
        GtDialogAction(
          key: confirmKey,
          role: GtDialogActionRole.danger,
          onPressed: () => Navigator.pop(context, true),
          label: action,
        ),
      ],
    ),
  );
  if (await navigator.push(dialog) != true) return false;
  await dialog.completed;
  return true;
}

/// 清空针对整本书，即使当前列表正在搜索，也不按可见卡片逐条删除。
Future<void> clearBookEntries(
  BuildContext context,
  WidgetRef ref,
  String bookId, {
  required bool bookmarks,
}) async {
  final repository = ref.read(annotationRepositoryProvider);
  final vm = ref.read(readerProvider.notifier);
  final label = bookmarks ? '书签' : '想法';
  final confirmed = await confirmEntryRemoval(
    context,
    title: '清空$label？',
    message: bookmarks
        ? '将删除本书的全部书签，包括搜索未显示的书签。此操作无法撤销。'
        : '将删除本书的全部想法和高亮，包括搜索未显示的条目。此操作无法撤销。',
    action: '清空',
  );
  if (!confirmed) return;
  try {
    if (bookmarks) {
      await repository.clearBookmarks(bookId);
    } else {
      await repository.clearBookNotes(bookId);
    }
  } catch (error, stack) {
    AppErrors.report(error, stack, operation: '清空$label失败', notify: false);
    if (context.mounted) vm.showNotice('$label没有清空成功，请重试');
  }
}

/// 先保留旧正文，等定位、选段和平台画面准备好后，再淡化交接。
Future<void> jumpToBookNote(
  WidgetRef ref,
  String bookId,
  Annotation note, {
  VoidCallback? onJumped,
}) async {
  final vm = ref.read(readerProvider.notifier);
  final session = ref.read(readerSessionProvider(bookId).notifier);
  final hold = session.usesOriginalWebView
      ? ref.read(originalLayoutProvider(bookId)).value?.holdPageDuringJump
      : null;
  Future<void> jump() async {
    if (onJumped == null) vm.closePanel(collapseControls: true);
    if (hold != null) {
      await hold(() => session.goToAnnotation(note));
    } else {
      await session.goToAnnotation(note);
    }
  }

  try {
    // 原书的临时截图要先撤下，再淡出正文旧图，否则会露出同一张旧页。
    await ref.read(readerProgressReturnProvider(bookId).notifier).jump(jump);
    onJumped?.call();
  } catch (error, appStack) {
    AppErrors.report(error, appStack, operation: '定位笔记失败');
    vm.showNotice(
      error is AnnotationLocationFailure ? error.message : '定位失败，请重试',
    );
  }
}

/// 跨书列表也复用现有草稿、保存及放弃修改确认，不另写一套编辑规则。
Future<void> editLibraryNote(
  BuildContext context,
  WidgetRef ref,
  Annotation note,
) async {
  final vm = ref.read(readerProvider.notifier);
  vm.openNoteEditor(
    NoteEditorRequest(
      range: note.range,
      quote: note.quote,
      chapterTitle: note.chapterTitle,
      existing: note,
    ),
  );
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Consumer(
      builder: (context, ref, _) {
        ref.listen(readerProvider.select((state) => state.note), (_, next) {
          if (next == null && context.mounted) Navigator.pop(context);
        });
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) vm.requestCloseNoteEditor();
          },
          child: Dialog(
            insetPadding: EdgeInsets.zero,
            backgroundColor: Colors.transparent,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: NoteEditorPanel(
                bookId: note.bookId,
                request:
                    ref.watch(readerProvider).note ??
                    NoteEditorRequest(
                      range: note.range,
                      quote: note.quote,
                      chapterTitle: note.chapterTitle,
                      existing: note,
                    ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
