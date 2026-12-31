import 'dart:io' show FileSystemException;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../core/concurrency/background_compute.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/services/shelf_books.dart';
import '../../../../domain/use_cases/delete_books.dart';
import '../../../../platform/channels/system_toast.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import '../../../core/widgets/gt_icon.dart';
import '../view_models/bookshelf_view_model.dart';
import '../view_models/visible_shelf_books.dart';
import 'book_group_sheet.dart';
import 'book_cover_sheet.dart';
import 'book_details_sheet.dart';

/// 两行三列，取消最后一本时仍保留操作栏。
class ShelfSelectionBar extends ConsumerStatefulWidget {
  const ShelfSelectionBar({
    super.key,
    required this.closing,
    required this.onClosed,
  });

  final bool closing;
  final VoidCallback onClosed;

  @override
  ConsumerState<ShelfSelectionBar> createState() => _ShelfSelectionBarState();
}

class _ShelfSelectionBarState extends ConsumerState<ShelfSelectionBar> {
  bool _savingPins = false;
  bool _showingDetails = false;

  Future<void> _setPins(
    List<Book> selected,
    ShelfSort sort, {
    required bool pinned,
  }) async {
    if (_savingPins) return;
    final repository = ref.read(bookRepositoryProvider);
    setState(() => _savingPins = true);
    try {
      // 筛选变化可能让部分已选书暂时不可见。它们也使用当前书架的排序方式。
      final ids = pinned
          ? await backgroundCompute(_orderedPinIds, (
              selected,
              sort,
            ), enabled: selected.length >= backgroundListThreshold)
          : selected.map((book) => book.id).toList();
      await repository.setShelfPins(ids, pinned: pinned);
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: pinned ? '置顶书籍失败' : '取消置顶失败');
    } finally {
      if (mounted) setState(() => _savingPins = false);
    }
  }

  Future<void> _showDetails(Book book) async {
    if (_showingDetails) return;
    setState(() => _showingDetails = true);
    try {
      final current = await ref.read(bookRepositoryProvider).findById(book.id);
      if (!mounted ||
          current == null ||
          !ref.read(bookshelfProvider).permits(current)) {
        return;
      }
      await showBookDetailsSheet(context, ref, book);
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '打开书籍详情失败');
    } finally {
      if (mounted) setState(() => _showingDetails = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final shelf = ref.watch(bookshelfProvider);
    final books = ref.watch(libraryBooksProvider).value ?? <Book>[];
    final visible = shelf.locked
        ? const <Book>[]
        : shelf.displayed(
            ref.watch(visibleShelfBooksProvider).value ?? const <Book>[],
          );
    final selected = books
        .where((b) => shelf.permits(b) && shelf.selectedIds.contains(b.id))
        .toList();
    final allPinned = selected.isNotEmpty && selected.every((b) => b.isPinned);
    final all =
        visible.isNotEmpty &&
        shelf.selectedIds.containsAll(visible.map((b) => b.id));
    Widget action(
      String key,
      String label,
      String icon,
      VoidCallback? press, {
      bool danger = false,
    }) {
      final color = press == null
          ? colors.textMuted
          : danger
          ? colors.danger
          : colors.textPrimary;
      return Expanded(
        child: GtButton.raw(
          key: ValueKey(key),
          tooltip: label,
          showTooltipOnWindows: false,
          borderRadius: BorderRadius.zero,
          onPressed: press,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GtIcon(icon, size: 26, color: color),
                const SizedBox(height: GtSpacing.s0),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 12, height: 1.4, color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 手势导航的手机常常不报底部 viewPadding（Home 手势区不占布局），
    // 只按 viewPadding 会让按钮贴着屏幕底边。手势区有值时用它，
    // 两者都为 0 时也至少留出 24dp，和系统底部导航区的高度相当。
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final bottomInset = math.max(
      math.max(
        viewPadding.bottom,
        MediaQuery.systemGestureInsetsOf(context).bottom,
      ),
      GtSpacing.s6,
    );
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: widget.closing ? 1 : 0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      onEnd: widget.closing ? widget.onClosed : null,
      builder: (_, value, child) =>
          FractionalTranslation(translation: Offset(0, value), child: child),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(top: BorderSide(color: colors.borderSubtle)),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            viewPadding.left,
            4,
            viewPadding.right,
            bottomInset,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  action(
                    'shelf-select-all',
                    all ? '取消全选' : '全选',
                    all ? GtIcons.deselectAll : GtIcons.selectAll,
                    () => ref
                        .read(bookshelfProvider.notifier)
                        .toggleSelectAll(visible.map((b) => b.id)),
                  ),
                  action(
                    'shelf-move-selected',
                    '分组',
                    GtIcons.folderInput,
                    selected.isEmpty
                        ? null
                        : () =>
                              showBookGroupSheet(context, ref, books: selected),
                  ),
                  action(
                    'shelf-cover-selected',
                    '自定义封面',
                    GtIcons.customCover,
                    selected.length != 1
                        ? null
                        : () => showBookCoverSheet(context, ref, selected),
                  ),
                ],
              ),
              Row(
                children: [
                  action(
                    'shelf-pin-selected',
                    allPinned ? '取消置顶' : '置顶',
                    allPinned ? GtIcons.pinOff : GtIcons.pin,
                    selected.isEmpty || _savingPins
                        ? null
                        : () => _setPins(
                            selected,
                            shelf.sort,
                            pinned: !allPinned,
                          ),
                  ),
                  action(
                    'shelf-details-selected',
                    '书籍详情',
                    GtIcons.bookDetails,
                    selected.length != 1 || _showingDetails
                        ? null
                        : () => _showDetails(selected.single),
                  ),
                  action(
                    'shelf-delete-selected',
                    '删除',
                    GtIcons.trash,
                    selected.isEmpty
                        ? null
                        : () => _confirmDelete(context, ref, books),
                    danger: true,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 删除所选书籍：先说明影响（占用空间、保留书籍记录），确认后再删。
  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    List<Book> visible,
  ) async {
    final shelf = ref.read(bookshelfProvider);
    final selected = [
      for (final book in visible)
        if (shelf.permits(book) && shelf.selectedIds.contains(book.id)) book,
    ];
    if (selected.isEmpty) return;

    await confirmShelfDelete(context, ref, selected, selection: true);
  }
}

/// 两种入口共用容量估算、删除确认和私密范围校验。
Future<void> confirmShelfDelete(
  BuildContext context,
  WidgetRef ref,
  List<Book> selected, {
  bool selection = false,
}) async {
  final deleteBooks = ref.read(deleteBooksProvider);
  int? size;
  try {
    size = await deleteBooks.estimateSize(selected.map((b) => b.id));
  } on FileSystemException catch (error, stack) {
    // 缓存清理或目录权限可能让容量估算失败。仍需让用户看见确认框并决定是否删除。
    AppErrors.report(error, stack, operation: '估算书籍占用失败', notify: false);
  }
  if (!context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => GtDialog(
      kind: GtDialogKind.delete,
      title: Text('删除 ${selected.length} 本书籍？'),
      content: Text(
        '会清理正文、封面、阅读进度、笔记、单书设置和统计，不能恢复；不删除目录中的原文件，'
        '${size == null ? '' : '共约 ${formatBytes(size)}，'}删除后书架不再显示。',
      ),
      actions: [
        GtDialogAction(
          key: const ValueKey('shelf-delete-cancel'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          label: '取消',
        ),
        GtDialogAction(
          key: const ValueKey('shelf-delete-confirm'),
          role: GtDialogActionRole.danger,
          onPressed: () => Navigator.of(dialogContext).pop(true),
          label: '删除',
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  final current = ref.read(bookshelfProvider);
  final currentIds = ref
      .read(libraryBooksProvider)
      .value
      ?.where(current.permits)
      .map((b) => b.id)
      .toSet();
  if (currentIds == null ||
      selected.any((book) => !currentIds.contains(book.id))) {
    return;
  }

  try {
    final result = await deleteBooks.run(
      selected.map((b) => b.id),
      now: DateTime.now().toUtc(),
    );
    if (!context.mounted) return;
    // 这些书已经从数据库流里消失，选择集合里也要去掉，避免残留选中态
    if (selection) {
      ref.read(bookshelfProvider.notifier).pruneSelection(result.undeletedIds);
    }
    SystemToast.show(
      result.undeletedIds.isNotEmpty
          ? '已删除 ${result.deletedCount} 本，${result.undeletedIds.length} 本未删除，请重试'
          : result.failedCount == 0
          ? '已删除 ${result.deletedCount} 本，释放 ${formatBytes(result.freedBytes)}'
          : '已删除 ${result.deletedCount} 本，其中 ${result.failedCount} 本的文件将在下次启动时清理',
    ).ignore();
  } catch (error, appStack) {
    AppErrors.report(error, appStack, operation: '删除书籍失败', notify: false);
    if (!context.mounted) return;
    AppErrors.report(error, appStack, operation: '删除书籍失败');
  }
}

List<String> _orderedPinIds((List<Book>, ShelfSort) input) {
  final (books, sort) = input;
  return sortShelfBooks(books, sort).map((book) => book.id).toList();
}
