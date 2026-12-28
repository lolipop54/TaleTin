import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerDeviceKind, PointerScrollEvent;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/book_group_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/book_cover.dart';
import '../../../core/widgets/decorations.dart';
import '../view_models/bookshelf_view_model.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';
import '../../../core/widgets/gt_liquid_tabs.dart';
import '../../../core/widgets/gt_press_surface.dart';
import '../../../../domain/models/book.dart';
import '../../../../platform/channels/system_toast.dart';
import 'invalid_book_dialog.dart';
import 'book_group_sheet.dart';
import 'private_pin.dart';

// 手机上条目本身没有按钮底色和缩放动画。直接复用整格点击区，保留读屏、长按和多选。
// 桌面端继续由原按钮处理鼠标、键盘和焦点。
Widget shelfBookAction({
  required VoidCallback onPressed,
  required VoidCallback? onLongPress,
  required Widget child,
  BorderRadius? borderRadius,
}) {
  if (defaultTargetPlatform != TargetPlatform.android ||
      WidgetsBinding
          .instance
          .platformDispatcher
          .accessibilityFeatures
          .accessibleNavigation) {
    return GtButton.raw(
      onPressed: onPressed,
      onLongPress: onLongPress,
      borderRadius: borderRadius,
      child: child,
    );
  }
  return Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      onLongPress: onLongPress,
      child: child,
    ),
  );
}

/// 书架网格条目：封面 + 角标 + 书名 + 作者。
///
/// 交互约定：
/// - 长按进入多选模式并选中这一本；
/// - 多选模式下点击切换选中状态，不再进入阅读页；
/// - 选中时封面压一层暗色并显示勾选圆点。
///
/// 排版约定：
/// - 书名最多两行（「书名 + 副标题」这类长书名一行放不下），作者一行，超出省略；
/// - 文字区占固定高度（按当前系统字号换算），封面用 Expanded 吃掉剩余高度，
///   所以系统字号或字体行高有差异时只会让封面略微变矮，不会出现像素溢出；
/// - 书名固定占两行的高度：短书名第二行留空，这样同一行里封面仍然完全等大。
class BookTile extends ConsumerWidget {
  const BookTile({
    super.key,
    required this.book,
    this.coverOverlay,
    this.onTapOverride,
    this.coverBytes,
    this.gridWidth,
  });

  /// 正常网格已经算好列宽，单独展示的条目才需要读取布局约束。
  final double? gridWidth;
  final Uint8List? coverBytes;
  final Widget? coverOverlay;
  final VoidCallback? onTapOverride;

  final Book book;

  /// 书名/作者字号与行高常量（网格比例计算复用同一套值）
  static const double titleFontSize = 11.5;
  static const double titleLineHeight = 1.35;
  static const double authorFontSize = 10.5;
  static const double authorLineHeight = 1.35;

  /// 书名最多显示的行数
  static const int titleMaxLines = 2;

  /// 单行行盒高度。
  ///
  /// 向上取整：引擎给出的行高是整数（例如 11.5 × 1.35 = 15.525 → 16），
  /// 按小数乘出来会少零点几像素，用在固定高度的区域里就会被判定溢出。
  static double _lineBox(
    double fontSize,
    double lineHeight,
    TextScaler scaler,
  ) => (scaler.scale(fontSize) * lineHeight).ceilToDouble();

  /// 书名区固定高度：按最大行数留位置，跟随系统字号缩放。
  static double titleBlockHeight(TextScaler scaler) =>
      _lineBox(titleFontSize, titleLineHeight, scaler) * titleMaxLines;

  /// 文字区目标高度：书名两行 + 作者一行，跟随系统字号缩放。
  static double textBlockHeight(TextScaler scaler) =>
      titleBlockHeight(scaler) +
      GtSpacing.s1 +
      _lineBox(authorFontSize, authorLineHeight, scaler);

  /// 条目内容高度：封面（含侧边书页）+ 间距 + 文字区。
  /// 网格比例与条目自身用同一个公式，保证封面在同一行里完全等大。
  static double contentHeightFor(double width, TextScaler scaler) =>
      width / GtSize.shelfBookRatio + GtSpacing.s2 + textBlockHeight(scaler);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.gtColors;
    final coverFile = ref.watch(bookCoverFileProvider)(book);
    final shelf = ref.watch(bookshelfProvider);
    final selecting = shelf.selectionMode;
    final selected = shelf.selectedIds.contains(book.id);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final flag = GtPalette.shelfProgress(
      dark: dark,
      finished: book.finished,
      unread: book.readProgress == null,
    );

    Widget buildTile(BuildContext context, double w) {
      final scaler = MediaQuery.textScalerOf(context);
      final titleStyle = GtText.bookTitle(
        selected ? colors.actionPrimary : colors.home.title,
        family: Theme.of(context).textTheme.bodyMedium?.fontFamily,
      ).copyWith(fontSize: titleFontSize, height: titleLineHeight);
      return shelfBookAction(
        borderRadius: BorderRadius.circular(GtRadius.control),
        onPressed:
            onTapOverride ??
            () => selecting
                ? ref.read(bookshelfProvider.notifier).toggleSelection(book.id)
                : openShelfBook(context, ref, book),
        onLongPress: coverOverlay != null
            ? null
            : () =>
                  ref.read(bookshelfProvider.notifier).beginSelection(book.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 封面吃掉文字区之外的剩余高度：格子高度一致，行内封面等大
            Expanded(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 多选模式下用勾选圆点替代进度角标，避免两套标记叠在一起
                  if (!selecting && coverOverlay == null)
                    Positioned(
                      top: -CoverFlag.flagHeight,
                      left: w * 0.65,
                      child: FractionalTranslation(
                        translation: const Offset(-0.5, 0),
                        child: CoverFlag(
                          label: book.flagLabel,
                          background: flag.fill,
                          foreground: flag.label,
                        ),
                      ),
                    ),
                  // 封面后画，标签底沿不覆盖书本（含分数像素边缘）。
                  Positioned.fill(
                    child: BookCover(
                      bound: true,
                      bookId: book.id,
                      format: book.format,
                      online: book.isOnline,
                      pinned: book.isPinned,
                      title: book.title,
                      author: book.author,
                      imagePath: coverFile,
                      choice: book.coverChoice,
                      imageBytes: coverBytes,
                      displayWidth: gridWidth,
                    ),
                  ),
                  if (coverOverlay case final overlay?)
                    Positioned.fill(child: overlay),
                  if (book.status == BookStatus.contentMissing)
                    const Positioned.fill(child: InvalidBookOverlay()),
                  if (selected && coverOverlay == null)
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.scrim.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(GtRadius.cover),
                          border: Border.all(
                            color: colors.actionPrimary,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  if (selecting && coverOverlay == null)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: ShelfSelectionDot(selected: selected),
                    ),
                ],
              ),
            ),
            const SizedBox(height: GtSpacing.s2),
            // 固定整个文字区高度，让Text自己排一次；作者仍紧跟实际书名，
            // 短书名余量留在底部，不再为了算余量额外创建TextPainter。
            SizedBox(
              height: textBlockHeight(scaler),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    book.title,
                    maxLines: titleMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                  const SizedBox(height: GtSpacing.s1),
                  Text(
                    book.authorLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GtText.caption(colors.home.muted).copyWith(
                      fontSize: authorFontSize,
                      height: authorLineHeight,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final width = gridWidth;
    return width == null
        ? LayoutBuilder(
            builder: (context, box) => buildTile(context, box.maxWidth),
          )
        : buildTile(context, width);
  }
}

/// 多选模式下的勾选圆点。
class ShelfSelectionDot extends StatelessWidget {
  const ShelfSelectionDot({super.key, required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        // 未选中用半透明白：在深色封面上不会变成一块白斑
        color: selected
            ? colors.actionPrimary
            : Colors.white.withValues(alpha: 0.35),
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? colors.actionPrimary : colors.borderControl,
          width: 1.5,
        ),
      ),
      // Center 让图标保持自身尺寸，不被圆点的紧约束放大
      child: selected
          ? Center(
              child: GtIcon(
                GtIcons.shelfCheck,
                size: 16,
                color: colors.onPrimary,
              ),
            )
          : null,
    );
  }
}

/// 横向展示分类与分组；排序与布局放在标题栏的更多菜单。
class ShelfFilterBar extends ConsumerWidget {
  const ShelfFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(bookshelfProvider);
    final vm = ref.read(bookshelfProvider.notifier);

    const tabs = <MapEntry<ShelfFilter, String>>[
      MapEntry(ShelfFilter.all, '全部'),
      MapEntry(ShelfFilter.reading, '在读'),
      MapEntry(ShelfFilter.finished, '已读'),
      MapEntry(ShelfFilter.ungrouped, '未分组'),
    ];

    final groups = ref.watch(bookGroupsProvider).value ?? const [];
    void editGroups() {
      if (ref.read(bookshelfProvider).selectionMode) {
        SystemToast.show('请先退出多选，再编辑分组').ignore();
        return;
      }
      showBookGroupSheet(context, ref);
    }

    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final behavior = ScrollConfiguration.of(context);
    final font = MediaQuery.textScalerOf(context).scale(13);
    final height = math.max(windows ? 30.0 : 28.0, (font * 1.25).ceil() + 10.0);
    final radius = BorderRadius.circular(GtRadius.pill);
    final visible = groups.where((g) => !g.hidden).toList(growable: false);
    final groupIndex = visible.indexWhere((g) => g.id == state.groupId);
    final selectedIndex = state.groupId == null
        ? tabs.indexWhere((t) => t.key == state.filter)
        : groupIndex < 0
        ? -1
        : tabs.length + groupIndex;
    final selectedColor = GtPalette.shelfChip(dark: dark, selected: true);

    // 两层的文字字重与间距一致，只用选中颜色覆盖液面经过的部分。
    Widget labelBody(String label, bool selected, bool showLock, Color color) =>
        Container(
          alignment: Alignment.center,
          height: height,
          padding: EdgeInsets.symmetric(horizontal: windows ? 13 : 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showLock) ...[
                GtIcon(GtIcons.shelfGroupLock, size: font * 1.25, color: color),
                const SizedBox(width: 3),
              ],
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: GtText.body(
                  color,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ).copyWith(fontSize: 13, height: 1.25),
              ),
            ],
          ),
        );
    Widget tab(
      Key key,
      String label,
      bool selected,
      bool moving,
      VoidCallback onTap, {
      bool showLock = false,
    }) {
      final chip = GtPalette.shelfChip(
        dark: dark,
        selected: selected && !moving,
      );
      return GtButton.raw(
        key: key,
        borderRadius: radius,
        onPressed: onTap,
        selected: selected,
        child: DecoratedBox(
          decoration: BoxDecoration(borderRadius: radius, color: chip.fill),
          child: labelBody(label, selected, showLock, chip.label),
        ),
      );
    }

    // 编辑按钮是最后一项，使用和标签相同的高度、间距及滚动位置。
    final row = GestureDetector(
      // 吞掉长按，避免松手被识别成一次筛选。读屏只提供点击操作。
      excludeFromSemantics: true,
      onLongPress: () {},
      child: GtLiquidTabs(
        index: selectedIndex,
        fill: selectedColor.fill,
        selectedLabels: () => Row(
          spacing: windows ? 8 : 6,
          children: [
            for (final item in tabs)
              labelBody(
                item.value,
                state.groupId == null && state.filter == item.key,
                false,
                selectedColor.label,
              ),
            for (final group in visible)
              labelBody(
                group.name,
                state.groupId == group.id,
                group.isPrivate && !group.hideTabIcon,
                selectedColor.label,
              ),
            SizedBox.square(dimension: height),
          ],
        ),
        row: (moving) => Row(
          spacing: windows ? 8 : 6,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in tabs)
              tab(
                ValueKey('shelf-tab-${item.value}'),
                item.value,
                state.groupId == null && state.filter == item.key,
                moving,
                () => vm.setFilter(item.key),
              ),
            for (final group in visible)
              tab(
                ValueKey('shelf-group-${group.id}'),
                group.name,
                state.groupId == group.id,
                moving,
                () async {
                  if (!group.isPrivate) {
                    vm.setGroup(group.id);
                    return;
                  }
                  if (!state.isPrivate &&
                      await verifyPrivate(context, ref, group.name) &&
                      context.mounted) {
                    vm.enterPrivate();
                  }
                },
                showLock: group.isPrivate && !group.hideTabIcon,
              ),
            Semantics(
              label: '编辑分组',
              child: GtButton.raw(
                key: const ValueKey('shelf-edit-groups'),
                customBorder: const CircleBorder(),
                onPressed: editGroups,
                child: GtPressSurface(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dark
                        ? GtPalette.roundActionDark
                        : GtPalette.roundAction,
                  ),
                  child: Container(
                    width: height,
                    height: height,
                    alignment: Alignment.center,
                    child: GtIcon(
                      GtIcons.shelfPencil,
                      size: 16,
                      color: GtPalette.shelfChip(
                        dark: dark,
                        selected: false,
                      ).label,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(
        left: GtSize.shelfPagePadding,
        right: windows ? GtSize.shelfPagePadding : 10,
      ),
      child: ScrollConfiguration(
        behavior: behavior.copyWith(
          scrollbars: false,
          dragDevices: {
            ...behavior.dragDevices,
            if (windows) PointerDeviceKind.mouse,
          },
        ),
        child: SingleChildScrollView(
          key: const ValueKey('shelf-filter-scroll'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.only(right: windows ? 0 : 14),
          child: windows
              ? Builder(
                  builder: (context) => Listener(
                    // 指针停在胶囊的间隙也能滚动，点击间隙仍不触发任何按钮。
                    behavior: HitTestBehavior.opaque,
                    // 触控板横滚由 Scrollable 自己处理，普通鼠标滚轮只在有溢出时接管。
                    onPointerSignal: (event) {
                      if (event is! PointerScrollEvent ||
                          event.scrollDelta.dx != 0) {
                        return;
                      }
                      final position = Scrollable.of(context).position;
                      if (position.maxScrollExtent <= 0) return;
                      GestureBinding.instance.pointerSignalResolver.register(
                        event,
                        (_) => position.pointerScroll(event.scrollDelta.dy),
                      );
                    },
                    child: row,
                  ),
                )
              : row,
        ),
      ),
    );
  }
}
