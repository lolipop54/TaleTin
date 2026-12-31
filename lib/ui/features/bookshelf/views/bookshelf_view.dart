import '../../../../app/di/book_group_providers.dart';
import '../widgets/shelf_selection_bar.dart';
import '../../import/widgets/folder_import.dart';
import '../widgets/spine/spine_shelf.dart';
import '../widgets/spine/spine_import_strip.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../../../domain/models/import_job.dart';
import '../../../../data/cloud/cloud_covers.dart';
import '../../cloud/cloud_model.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/router/app_router.dart';
import '../../../../app/router/main_pages_ready.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../platform/channels/original_webview_warmup.dart';
import '../../../../platform/channels/windows_document_platform.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/book_cover.dart';
import '../../../core/widgets/gt_icon.dart';
import '../../../core/widgets/gt_round_action_button.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/frame_fade.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/models/reading_settings.dart';
import '../widgets/invalid_book_dialog.dart';
import '../view_models/bookshelf_view_model.dart';
import '../view_models/visible_shelf_books.dart';
import '../view_models/shelf_preferences_controller.dart';
import '../widgets/bookshelf_widgets.dart';
import '../widgets/shelf_action_button.dart';
import '../widgets/shelf_header.dart';
import '../widgets/shelf_scroll_area.dart';
import '../widgets/shelf_startup.dart';
import '../widgets/shelf_nearby.dart';
import '../widgets/windows_shelf_drop_area.dart';
import '../../import/widgets/shelf_import_tile.dart';
import '../../import/view_models/import_view_model.dart';

/// 书架页（参考图 01）：
/// 标题栏（品牌名 + 搜索／导入／更多）→ 可展开搜索 → 筛选 → 书籍。
///
/// 长按书籍进入多选模式，可在底部菜单操作选中的书籍。
/// 书籍来自数据库流；数据未就绪时显示稳定加载态，不先闪一个空书架。
class BookshelfView extends ConsumerStatefulWidget {
  const BookshelfView({super.key});

  @override
  ConsumerState<BookshelfView> createState() => _BookshelfViewState();
}

class _BookshelfViewState extends ConsumerState<BookshelfView>
    with SingleTickerProviderStateMixin {
  bool _closingSelection = false;
  bool _choosingFiles = false;
  ShelfStartup? _startup;

  @override
  void initState() {
    super.initState();
    // 只观察书库列表。滚动、切换书架样式和封面控件重建不发网络请求。
    ref.listenManual(libraryBooksProvider, (_, value) {
      final books = value.value;
      if (books == null || !books.any(CloudCovers.missing)) return;
      ref.read(cloudProvider.future).then((model) {
        if (mounted) model.covers?.restore(books);
      }).ignore();
    }, fireImmediately: true);
    // 只有应用尚未发出首帧时挂载的书架才有资格播放。普通路由重建、
    // 恢复备份重建主页或从阅读页回来，都不能重新取得这次机会。
    if (!WidgetsBinding.instance.sendFramesToEngine &&
        context.getInheritedWidgetOfExactType<MainPagesReady>() != null) {
      _startup = ShelfStartup(
        this,
        windows: defaultTargetPlatform == TargetPlatform.windows,
      );
    }
  }

  @override
  void dispose() {
    _startup?.dispose();
    super.dispose();
  }

  Future<void> _openImport() async {
    if (defaultTargetPlatform != TargetPlatform.windows) {
      context.push(AppRoutes.import);
      return;
    }
    if (_choosingFiles) return;
    _choosingFiles = true;
    try {
      final documents = await ref
          .read(documentPlatformProvider)
          .pickDocuments();
      if (!mounted || documents.isEmpty) return;
      // 与安卓文件管理页共用书架导入队列和进度占位。
      unawaited(ref.read(importProvider.notifier).enqueue(documents));
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '打开导书文件选择器失败');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开文件选择器，请重试')));
    } finally {
      _choosingFiles = false;
    }
  }

  Future<void> _importDroppedFiles(List<String> paths) async {
    if (paths.isEmpty) return;
    final documents = await windowsDroppedBooks(paths);
    if (!mounted) return;
    if (documents.isNotEmpty) {
      unawaited(ref.read(importProvider.notifier).enqueue(documents));
    }
    final skipped = paths.length - documents.length;
    if (skipped > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            documents.isEmpty ? '没有可导入的书籍文件' : '已跳过 $skipped 项不可导入的文件或文件夹',
          ),
        ),
      );
    }
  }

  void _closeSelection() {
    if (_closingSelection) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      ref.read(bookshelfProvider.notifier).clearSelection();
      return;
    }
    setState(() => _closingSelection = true);
  }

  void _finishClosingSelection() {
    setState(() => _closingSelection = false);
    // 多选状态一直保留到面板滑出。此时退出才能让底部主导航开始滑入。
    ref.read(bookshelfProvider.notifier).clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final shelf = ref.watch(bookshelfProvider);
    final library = ref.watch(libraryBooksProvider);
    final visible = ref.watch(visibleShelfBooksProvider);
    final groups = ref.watch(bookGroupsProvider);
    // 排序和布局一起等：偏好没读好之前不显示书架，避免先闪默认网格。
    final preferences = ref.watch(shelfPreferencesProvider);
    final startup = _startup;
    if (startup != null && !startup.finished) {
      final pages = context
          .dependOnInheritedWidgetOfExactType<MainPagesReady>()!;
      if (!pages.isCurrent ||
          !pages.shelfActive ||
          !(ModalRoute.isCurrentOf(context) ?? true) ||
          MediaQuery.disableAnimationsOf(context) ||
          shelf.filter != ShelfFilter.all ||
          shelf.groupId != null ||
          shelf.query.isNotEmpty ||
          shelf.selectionMode ||
          preferences.hasError ||
          groups.hasError ||
          visible.hasError ||
          (visible.hasValue && visible.requireValue.isEmpty)) {
        startup.finish();
      } else if (pages.ready &&
          preferences.hasValue &&
          groups.hasValue &&
          visible.hasValue &&
          !visible.isLoading) {
        startup.start();
      }
    }
    if (!preferences.hasValue) {
      return Scaffold(
        body: preferences.hasError
            ? GtErrorView(
                title: '书架设置读取失败',
                message: '${preferences.error}',
                onRetry: () => ref.invalidate(shelfPreferencesProvider),
              )
            : const GtLoadingView(label: '正在整理书架…'),
      );
    }
    // 分类和书籍一起就绪，避免先出现四个默认分类、随后再补分组。
    if (!groups.hasValue) {
      return Scaffold(
        body: groups.hasError
            ? GtErrorView(
                title: '分组读取失败',
                message: '${groups.error}',
                onRetry: () => ref.invalidate(bookGroupsProvider),
              )
            : const GtLoadingView(label: '正在整理书架…'),
      );
    }

    final route = ModalRoute.of(context);
    if (ReadingLayoutMode.originalIncluded &&
        route?.isCurrent != false &&
        library.value?.any((book) => book.format.usesOriginalWebView) == true) {
      OriginalWebViewWarmup.schedule(
        allowed: () => context.mounted && (route?.isCurrent ?? true),
      );
    }
    // 普通标题和多选工具栏共用行高；多选工具栏仍需 48dp 内容区，
    // 顶部三个普通按钮缩至 36dp，进入多选也不推移搜索框。
    final scaler = MediaQuery.textScalerOf(context);
    final headerHeight = math.max(
      GtSpacing.s5 +
          scaler.scale(GtSize.mainPageTitle) * GtSize.mainTitleLineHeight,
      GtSpacing.s4 + math.max(48.0, scaler.scale(15) * 1.5 + GtSpacing.s2 * 2),
    );
    final body = SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            key: ValueKey(shelf.isPrivate),
            height: headerHeight,
            onImport: _openImport,
            selectionHeader: shelf.selectionMode
                ? _buildSelectionHeader(shelf, colors)
                : null,
          ),
          const SizedBox(height: 10),
          const ShelfFilterBar(),
          if (shelf.layout == ShelfLayout.spine &&
              !MediaQuery.disableAnimationsOf(context))
            const AnimatedSize(
              alignment: Alignment.topCenter,
              duration: Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              child: ShelfImportProgress(),
            )
          else
            const ShelfImportProgress(),
          Expanded(
            child: FrameFade(
              privateScope: shelf.isPrivate,
              background: colors.canvas,
              ready: !visible.isLoading,
              waitForImages: true,
              revision: (shelf.filter, shelf.groupId, shelf.sort, shelf.layout),
              child: ColoredBox(
                key: ValueKey(shelf.isPrivate),
                color: colors.canvas,
                child: visible.hasValue
                    ? _buildBody(
                        ref,
                        shelf.displayed(visible.requireValue),
                        hasBooks:
                            shelf.isPrivate ||
                            (library.value?.any(shelf.permits) ?? false),
                        query: shelf.query.trim(),
                      )
                    : visible.hasError
                    ? GtErrorView(
                        title: '书架读取失败',
                        message: '${visible.error}',
                        onRetry: () => ref.invalidate(libraryBooksProvider),
                      )
                    : const GtLoadingView(label: '正在整理书架…'),
              ),
            ),
          ),
        ],
      ),
    );
    return PopScope(
      // 多选模式下按返回键先退出多选，不直接退出应用
      canPop: !shelf.selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && shelf.selectionMode) _closeSelection();
      },
      child: IgnorePointer(
        ignoring: _closingSelection,
        child: Scaffold(
          // 内容仍滚动到操作栏背后；Scaffold 按两行菜单的实际高度预留滚动余量。
          extendBody: true,
          bottomNavigationBar: shelf.selectionMode
              ? ShelfSelectionBar(
                  closing: _closingSelection,
                  onClosed: _finishClosingSelection,
                )
              : null,
          body: defaultTargetPlatform == TargetPlatform.windows
              ? WindowsShelfDropArea(
                  enabled:
                      visible.hasValue &&
                      !shelf.selectionMode &&
                      (ModalRoute.isCurrentOf(context) ?? true) &&
                      MainPagesReady.shelfIsInteractive(context),
                  onDrop: (paths) => unawaited(_importDroppedFiles(paths)),
                  child: body,
                )
              : body,
        ),
      ),
    );
  }

  Widget _buildSelectionHeader(BookshelfState shelf, GtColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 0),
      child: Row(
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: TooltipVisibility(
              visible: false,
              child: GtRoundActionButton(
                key: const ValueKey('shelf-close-selection'),
                tooltip: '退出多选',
                icon: GtIcons.close,
                onPressed: _closeSelection,
              ),
            ),
          ),
          const SizedBox(width: GtSpacing.s2),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '已选 ${shelf.selectedIds.length} 本',
                style: GtText.pageTitle(colors.textPrimary),
              ),
            ),
          ),
          GtButton(
            key: const ValueKey('shelf-exit-selection'),
            style: shelfSheetActionStyle(colors),
            onPressed: _closeSelection,
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  /// 有数据后按「空书架 / 搜索无结果 / 列表」三种情况展示。
  Widget _buildBody(
    WidgetRef ref,
    List<Book> books, {
    required bool hasBooks,
    required String query,
  }) {
    if (books.isNotEmpty ||
        (!ref.watch(bookshelfProvider).isPrivate &&
            ref.watch(shelfImportItemsProvider).isNotEmpty)) {
      return _buildGrid(ref, books);
    }
    // 书架本身为空与「搜索无结果」是两种不同状态
    if (!hasBooks && query.isEmpty) {
      return GtEmptyView(
        icon: GtIcons.folderPlus,
        title: '书架还是空的',
        message: '导入 EPUB 或 TXT，开始阅读吧',
        actionLabel: '导入书籍',
        onAction: _openImport,
      );
    }
    return GtEmptyView(
      icon: GtIcons.search,
      title: query.isEmpty ? '没有符合条件的书籍' : '没有找到「$query」',
      message: query.isEmpty ? '换个筛选条件试试' : '换个关键词试试',
    );
  }

  /// 自适应网格：按封面最小宽度计算能放几列，再按窗口形状限制列数。
  Widget _buildGrid(WidgetRef ref, List<Book> books) {
    final shelf = ref.watch(bookshelfProvider);
    final imports = shelf.isPrivate
        ? const <String, ImportItem>{}
        : ref.watch(shelfImportItemsProvider);
    if (shelf.layout == ShelfLayout.spine) {
      _startup?.finish();
      // 普通滑动直接复用已排序的书目。仅导入队列非空时拼接待交接的书。
      final volumes = imports.isEmpty ? books : <Book>[];
      if (imports.isNotEmpty) {
        final active = {
          for (final b in ref.watch(libraryBooksProvider).value ?? <Book>[])
            if (shelf.permits(b) && b.status == BookStatus.active) b.id: b,
        };
        final handedOff = <String>{};
        for (final entry in imports.entries) {
          final item = entry.value;
          final completed = active[item.bookId];
          if ((item.stage == ImportStage.done ||
                  item.stage == ImportStage.duplicate) &&
              completed != null) {
            if (handedOff.add(completed.id)) volumes.add(completed);
          }
        }
        volumes.addAll(books.where((b) => !handedOff.contains(b.id)));
      }
      final content = Column(
        children: [
          SpineImportStrip(
            key: ValueKey(shelf.isPrivate),
            items: imports,
            batchActive:
                !shelf.isPrivate &&
                ref.watch(
                  importProvider.select(
                    (s) => s.batchProgress?.stopping == false,
                  ),
                ),
          ),
          if (volumes.isNotEmpty)
            Expanded(
              child: SpineShelf(
                key: ValueKey((shelf.groupId, shelf.filter, shelf.query)),
                books: volumes,
                coverPath: ref.watch(bookCoverFileProvider),
              ),
            ),
        ],
      );
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(ref.context).bottom,
        ),
        child: LayoutBuilder(
          builder: (context, area) {
            // 极矮横屏或小窗口下，让整行导入卡和书架一起滚动。
            if (area.maxHeight < 195 && imports.isNotEmpty) {
              return SingleChildScrollView(
                child: SizedBox(height: 400, child: content),
              );
            }
            return content;
          },
        ),
      );
    }
    final ready = {
      for (final book in ref.watch(libraryBooksProvider).value ?? <Book>[])
        if (shelf.permits(book)) book.id: book,
    };
    final committingIds = imports.values.map((item) => item.bookId).toSet();
    books = [
      for (final entry in imports.entries)
        importPlaceholder(entry.key, entry.value),
      ...books.where((book) => !committingIds.contains(book.id)),
    ];
    final startup = _startup;
    if (imports.isNotEmpty) startup?.finish();
    // 批量导入结束前保留每本书的位置；完成项原位交给正式书籍。
    Widget tile(int index, {double? gridWidth}) {
      final book = books[index];
      final item = imports[book.id];
      final completed =
          item != null &&
              (item.stage == ImportStage.done ||
                  item.stage == ImportStage.duplicate) &&
              ready[item.bookId]?.status == BookStatus.active
          ? ready[item.bookId]
          : null;
      final displayed = completed ?? book;
      // 把滚动列表默认给每本书的重绘边界放到动效里面，移动时复用已画好的内容。
      final content = RepaintBoundary(
        child: item != null && completed == null
            ? ShelfImportTile(
                book: book,
                item: item,
                listMode: gridWidth == null,
              )
            : gridWidth == null
            ? _ListRow(book: displayed)
            : BookTile(book: displayed, gridWidth: gridWidth),
      );
      return ShelfEntry(
        key: ValueKey(book.id),
        child: startup?.tile(index, content) ?? content,
      );
    }

    final gridView = shelf.gridView;
    final coverPath = ref.watch(bookCoverFileProvider);
    return ShelfScrollToTop(
      builder: (scroll) => LayoutBuilder(
        builder: (context, constraints) {
          // 在 Scaffold 的 body 内读取 extendBody 提供的实际底栏高度。
          // 多选时这里包含两行操作和手势区，普通模式则继承主导航占位。
          final bottomPadding =
              GtSpacing.s4 + MediaQuery.paddingOf(context).bottom;
          const gap = GtSize.shelfColumnGap;
          // 网格自身左右有页边距，列数与单元宽度都按内容宽度计算
          final contentWidth =
              constraints.maxWidth - GtSize.shelfPagePadding * 2;
          final windows = defaultTargetPlatform == TargetPlatform.windows;
          const windowsMaxColumns = 12;
          // 超宽窗口达到 12 列后，保留右侧空白，不继续放大封面。
          final gridWidth = windows
              ? math.min(
                  contentWidth,
                  windowsMaxColumns * 144 + (windowsMaxColumns - 1) * gap,
                )
              : contentWidth;
          final windowSize = MediaQuery.sizeOf(context);
          // 用应用窗口判断横屏空间，分屏时仍按实际可用宽度减列。
          final wideLandscape =
              windowSize.width > windowSize.height && windowSize.height >= 600;
          final columns = ((gridWidth + gap) / (GtSize.shelfMinItemWidth + gap))
              .floor()
              .clamp(1, windows ? windowsMaxColumns : (wideLandscape ? 8 : 6));
          final itemWidth = (gridWidth - gap * (columns - 1)) / columns;
          // 比例与 BookTile 的内容高度同源（含系统字号缩放），
          // 避免封面被拉伸压缩或文字溢出
          final aspectRatio =
              itemWidth /
              BookTile.contentHeightFor(
                itemWidth,
                MediaQuery.textScalerOf(context),
              );
          final rowHeight = gridView
              ? itemWidth / aspectRatio + GtSize.shelfRowGap
              : GtSize.listBookWidth / GtSize.shelfBookRatio + GtSpacing.s3;
          if (startup != null && !startup.finished) {
            final rows = ((constraints.maxHeight - bottomPadding) / rowHeight)
                .ceil();
            startup.layout(
              scroll,
              math.min(
                books.length,
                math.max(0, rows) * (gridView ? columns : 1),
              ),
            );
          }
          Widget nearby(Widget child) => ShelfNearby(
            entrance: !windows && startup != null && !startup.finished
                ? startup.entrance
                : null,
            scroll: scroll,
            books: books,
            coverPath: coverPath,
            columns: gridView ? columns : 1,
            width: gridView ? itemWidth : GtSize.listBookWidth,
            rowHeight: rowHeight,
            child: child,
          );
          if (!gridView) {
            return nearby(
              ListView.separated(
                controller: scroll,
                addRepaintBoundaries: false,
                // 提前一屏准备条目及图片，避免封面刚进入视口才开始解码。
                scrollCacheExtent: const ScrollCacheExtent.viewport(1),
                padding: EdgeInsets.fromLTRB(
                  GtSize.shelfPagePadding,
                  GtSpacing.s4,
                  GtSize.shelfPagePadding,
                  bottomPadding,
                ),
                itemCount: books.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: GtSpacing.s3),
                itemBuilder: (context, index) => tile(index),
              ),
            );
          }
          return nearby(
            GridView.builder(
              controller: scroll,
              addRepaintBoundaries: false,
              scrollCacheExtent: const ScrollCacheExtent.viewport(1),
              // 顶部 16dp 留给滚动渐隐，第一排的进度标签也要完全避开这段区域。
              padding: EdgeInsets.fromLTRB(
                GtSize.shelfPagePadding,
                GtSpacing.s4 + 20,
                GtSize.shelfPagePadding + (contentWidth - gridWidth),
                bottomPadding,
              ),
              gridDelegate: ShelfGridDelegate(
                crossAxisCount: columns,
                crossAxisSpacing: gap,
                mainAxisSpacing: GtSize.shelfRowGap,
                // 整本书 + 书名两行 + 作者一行的精确比例
                childAspectRatio: aspectRatio,
              ),
              itemCount: books.length,
              itemBuilder: (context, index) =>
                  tile(index, gridWidth: itemWidth),
            ),
          );
        },
      ),
    );
  }
}

/// 列表模式行（横向封面 + 信息）。
class _ListRow extends ConsumerWidget {
  const _ListRow({required this.book});

  static const _coverWidth = GtSize.listBookWidth;
  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.gtColors;
    final coverFile = ref.watch(bookCoverFileProvider)(book);
    final shelf = ref.watch(bookshelfProvider);
    final selecting = shelf.selectionMode;
    final selected = shelf.selectedIds.contains(book.id);
    final vm = ref.read(bookshelfProvider.notifier);
    return shelfBookAction(
      onPressed: () => selecting
          ? vm.toggleSelection(book.id)
          : openShelfBook(context, ref, book),
      onLongPress: () => vm.beginSelection(book.id),
      child: Row(
        children: [
          if (selecting) ...[
            ShelfSelectionDot(selected: selected),
            const SizedBox(width: GtSpacing.s2),
          ],
          SizedBox(
            width: _coverWidth,
            child: Stack(
              children: [
                BookCover(
                  bound: true,
                  bookId: book.id,
                  displayWidth: _coverWidth,
                  format: book.format,
                  online: book.isOnline,
                  pinned: book.isPinned,
                  title: book.title,
                  author: book.author,
                  imagePath: coverFile,
                  choice: book.coverChoice,
                ),
                if (book.status == BookStatus.contentMissing)
                  const Positioned.fill(child: InvalidBookOverlay()),
              ],
            ),
          ),
          const SizedBox(width: GtSpacing.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 列表模式横向更宽，同样放宽到两行
                Text(
                  book.title,
                  maxLines: BookTile.titleMaxLines,
                  overflow: TextOverflow.ellipsis,
                  style: GtText.bookTitle(
                    selected ? colors.actionPrimary : colors.home.title,
                  ),
                ),
                const SizedBox(height: GtSpacing.s1),
                Text(
                  book.authorLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GtText.caption(colors.home.muted),
                ),
              ],
            ),
          ),
          Text(
            book.flagLabel,
            style: GtText.caption(
              book.finished
                  ? (Theme.of(context).brightness == Brightness.dark
                        ? GtPalette.completedDark
                        : GtPalette.completed)
                  : book.readProgress == null
                  ? colors.textMuted
                  : colors.actionPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
