import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';

/// 行名用于移动书籍，右侧放管理按钮或排序手柄。
class BookGroupRow extends StatelessWidget {
  const BookGroupRow({
    super.key,
    required this.name,
    required this.selected,
    required this.onTap,
    this.first = false,
    this.last = false,
    this.private = false,
    this.hidden = false,
    this.showActions = false,
    this.dragIndex,
    this.dragEnabled = false,
    this.onMoveUp,
    this.onMoveDown,
    this.onEdit,
    this.onDelete,
  });
  final bool first, last, private, hidden;
  final String name;
  final bool selected;
  final bool showActions, dragEnabled;
  final VoidCallback? onTap, onMoveUp, onMoveDown, onEdit, onDelete;
  final int? dragIndex;

  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    final icon = private
        ? GtIcons.groupLock
        : first
        ? GtIcons.inbox
        : GtIcons.groupFolder;
    const corner = Radius.circular(17);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.vertical(
          top: first ? corner : Radius.zero,
          bottom: last ? corner : Radius.zero,
        ),
      ),
      padding: EdgeInsets.fromLTRB(6, first ? 4 : 0, 6, last ? 4 : 0),
      child: Column(
        children: [
          if (!first)
            Divider(
              height: 1,
              thickness: 0.6,
              indent: 39,
              endIndent: 10,
              color: c.borderSubtle,
            ),
          Container(
            margin: const EdgeInsets.symmetric(vertical: 2),
            constraints: const BoxConstraints(minHeight: 48),
            // 边框向内绘制，选中前后不挤动文字、图标或三点按钮。
            padding: selected ? null : const EdgeInsets.all(1),
            decoration: selected
                ? BoxDecoration(
                    color: c.actionPrimary.withValues(alpha: .10),
                    border: Border.all(
                      color: c.actionPrimary.withValues(alpha: .72),
                      strokeAlign: BorderSide.strokeAlignInside,
                    ),
                    borderRadius: BorderRadius.circular(11),
                  )
                : null,
            child: Row(
              children: [
                Expanded(
                  child: GtButton.raw(
                    selected: selected,
                    onPressed: onTap,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 12, 4, 12),
                      child: Row(
                        children: [
                          GtIcon(icon, size: 21, color: c.textSecondary),
                          const SizedBox(width: 7),
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GtText.body(
                                selected ? c.actionPrimary : c.textPrimary,
                              ).copyWith(fontSize: 15),
                            ),
                          ),
                          if (hidden) ...[
                            const SizedBox(width: 6),
                            GtIcon(
                              GtIcons.eyeOff,
                              size: 16,
                              color: c.textMuted,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (showActions) _GroupMenu(row: this),
                if (dragIndex != null)
                  Semantics(
                    label: '拖动调整$name的顺序',
                    customSemanticsActions: {
                      const CustomSemanticsAction(label: '上移'): ?onMoveUp,
                      const CustomSemanticsAction(label: '下移'): ?onMoveDown,
                    },
                    child: ReorderableDragStartListener(
                      key: ValueKey('book-group-drag-$name'),
                      index: dragIndex!,
                      enabled: dragEnabled,
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: GtIcon(GtIcons.reorder, color: c.textMuted),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupMenu extends StatefulWidget {
  const _GroupMenu({required this.row});
  final BookGroupRow row;
  @override
  State<_GroupMenu> createState() => _GroupMenuState();
}

class _GroupMenuState extends State<_GroupMenu> {
  bool open = false;

  Future<void> show() async {
    final row = widget.row;
    final box = context.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final scale = MediaQuery.textScalerOf(context).scale(14);
    final height = math.max(windows ? 29.0 : 32.0, scale * 1.4 + 8);
    final width = math.max(windows ? 94.0 : 98.0, scale * 2 + 54);
    final colors = context.gtColors;
    setState(() => open = true);
    // 单独的屏障只收起菜单，避免点到下方移动目标。
    final edit = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 90),
      pageBuilder: (ctx, _, _) {
        final screen = MediaQuery.sizeOf(ctx);
        final safe = MediaQuery.paddingOf(ctx);
        final maxY = screen.height - safe.bottom - height * 2 - 17;
        final top = rect.bottom - 3 <= maxY
            ? rect.bottom - 3
            : rect.top - height * 2 - 7;
        Widget option(bool edit, String label, String icon, Color color) =>
            GtButton.raw(
              key: ValueKey(
                'book-group-${edit
                    ? 'edit'
                    : row.private
                    ? 'visibility'
                    : 'delete'}-${row.name}',
              ),
              onPressed: () => Navigator.pop(ctx, edit),
              child: SizedBox(
                height: height,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GtIcon(icon, size: 16, color: color),
                    const SizedBox(width: 9),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        color: color,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
            );
        return Stack(
          children: [
            Positioned(
              left: (rect.right - width - 6)
                  .clamp(6.0, math.max(6, screen.width - width - 6))
                  .toDouble(),
              top: top
                  .clamp(safe.top + 4, math.max(safe.top + 4, maxY))
                  .toDouble(),
              width: width,
              child: Material(
                color: colors.surface,
                elevation: 5,
                shadowColor: Colors.black38,
                borderRadius: BorderRadius.circular(11),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      option(true, '编辑', GtIcons.pencil, colors.textPrimary),
                      Divider(
                        indent: 10,
                        endIndent: 10,
                        height: 1,
                        thickness: .6,
                        color: colors.borderSubtle,
                      ),
                      if (row.private)
                        option(
                          false,
                          row.hidden ? '显示' : '隐藏',
                          row.hidden ? GtIcons.eye : GtIcons.eyeOff,
                          colors.textPrimary,
                        )
                      else
                        option(false, '删除', GtIcons.trash, colors.danger),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted) return;
    setState(() => open = false);
    if (edit != null) (edit ? row.onEdit : row.onDelete)?.call();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: '更多操作${widget.row.name}',
      child: GtButton.raw(
        key: ValueKey('book-group-more-${widget.row.name}'),
        onPressed: open || widget.row.onEdit == null ? null : show,
        child: SizedBox.square(
          dimension: 48,
          child: Center(
            child: Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: open
                    ? (dark ? const Color(0xff404044) : const Color(0xffebebed))
                    : null,
              ),
              child: GtIcon(
                GtIcons.moreVertical,
                size: 19,
                color: context.gtColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
