import 'package:flutter/material.dart';

import '../../../../core/theme/gt_tokens.dart';
import '../../../../core/theme/reading_theme.dart';
import '../../../../core/widgets/gt_button.dart';
import '../reader_list_card.dart';
import 'annotation_text.dart';

/// 书签与想法共用卡片，只有想法（包括纯高亮）提供编辑入口。
class ReaderAnnotationItem extends StatefulWidget {
  const ReaderAnnotationItem({
    super.key,
    required this.date,
    required this.quote,
    required this.location,
    required this.onJump,
    required this.onDelete,
    required this.onClear,
    this.onEdit,
    this.quoteHighlight,
    this.body = '',
  });

  final String date;
  final String quote;
  final Color? quoteHighlight;
  final String location;
  final VoidCallback onJump;
  final VoidCallback onDelete;
  final VoidCallback onClear;
  final VoidCallback? onEdit;
  final String body;

  @override
  State<ReaderAnnotationItem> createState() => _ReaderAnnotationItemState();
}

enum _CardAction { edit, delete, clear }

class _ReaderAnnotationItemState extends State<ReaderAnnotationItem> {
  bool _menuOpen = false;

  Future<void> _showActions() async {
    final bookmark = widget.onEdit == null;
    final colors = context.gtColors;
    final danger = ReadingCardColors.of(context).delete;
    // 长按松手后仍标出操作对象。取消、点遮罩或返回时一起恢复底色。
    setState(() => _menuOpen = true);
    final action = await showModalBottomSheet<_CardAction>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      showDragHandle: false,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      barrierColor: Colors.black.withValues(alpha: .18),
      builder: (context) {
        Widget option(String text, _CardAction? value) => GtButton.raw(
          onPressed: () => Navigator.pop(context, value),
          borderRadius: BorderRadius.zero,
          child: Container(
            alignment: Alignment.center,
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 16,
                color: value == _CardAction.delete || value == _CardAction.clear
                    ? danger
                    : colors.textPrimary,
              ),
            ),
          ),
        );
        final line = Divider(
          height: 1,
          thickness: .5,
          color: colors.borderSubtle,
        );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!bookmark) ...[option('编辑想法', _CardAction.edit), line],
                option(bookmark ? '删除书签' : '删除想法', _CardAction.delete),
                line,
                option(bookmark ? '清空书签' : '清空想法', _CardAction.clear),
                Container(
                  height: 6,
                  color: colors.borderSubtle.withValues(alpha: .4),
                ),
                option('取消', null),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    setState(() => _menuOpen = false);
    switch (action) {
      case _CardAction.edit:
        widget.onEdit!();
      case _CardAction.delete:
        widget.onDelete();
      case _CardAction.clear:
        widget.onClear();
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final palette = ReadingCardColors.of(context);
    final bookmark = widget.onEdit == null;
    return ReaderListCard(
      chapter: widget.location,
      onJump: widget.onJump,
      onLongPress: _showActions,
      menuOpen: _menuOpen,
      footer: LayoutBuilder(
        builder: (context, constraints) => Text(
          widget.date,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: constraints.maxWidth <= 256 ? 10.5 : 11.5,
            height: 1.45,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.quote.isNotEmpty)
            AnnotationText(
              text: widget.quote,
              label: '原文',
              maxLines: bookmark ? 3 : 5,
              expandable: false,
              highlight: widget.quoteHighlight?.withValues(
                alpha: palette.highlightOpacity,
              ),
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: bookmark ? 15 : 14,
              ),
            ),
          if (widget.body.isNotEmpty) ...[
            if (widget.quote.isNotEmpty) const SizedBox(height: 10),
            AnnotationText(
              text: widget.body,
              label: '想法',
              style: TextStyle(color: palette.thought, fontSize: 12.5),
            ),
          ],
        ],
      ),
    );
  }
}
