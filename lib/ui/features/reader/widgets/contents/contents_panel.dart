import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/gt_tokens.dart';
import '../../../../core/widgets/gt_icon.dart';
import '../../view_models/reader_view_model.dart';
import '../reader_sheet.dart';
import '../reader_desktop_layout.dart';
import 'bookmark_tab.dart';
import 'book_notes_tab.dart';
import 'contents_pager.dart';
import 'contents_scroll_area.dart';
import 'toc_tab.dart';
import 'pdf_toc_tab.dart';
import 'picture_toc_tab.dart';
import '../../view_models/pdf_book_provider.dart';

/// 目录、书签与笔记的综合面板装配入口。
class PanelContents extends ConsumerStatefulWidget {
  const PanelContents({
    super.key,
    required this.state,
    required this.bookId,
    this.pinButton,
    this.listFocus,
    this.onJumped,
  });

  final Widget? pinButton;
  final FocusNode? listFocus;
  final VoidCallback? onJumped;

  final ReaderState state;
  final String bookId;

  @override
  ConsumerState<PanelContents> createState() => _PanelContentsState();
}

class _PanelContentsState extends ConsumerState<PanelContents> {
  final _searchController = TextEditingController();
  final _pagerKey = GlobalKey();
  bool _pictureList = false;
  late final _tabPosition = ValueNotifier<double>(
    widget.state.contentsTab
        .clamp(0, ref.read(textToolsProvider(widget.bookId)) ? 2 : 1)
        .toDouble(),
  );

  @override
  void dispose() {
    _searchController.dispose();
    _tabPosition.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final vm = ref.read(readerProvider.notifier);
    final colors = context.gtColors;
    final pdf = ref.watch(pdfModeProvider(widget.bookId));
    final inDrawer = widget.pinButton != null;
    final pictures = ref.watch(pictureModeProvider(widget.bookId));
    final textTools = !pdf && !pictures;
    final titles = ['目录', '书签', if (textTools) inDrawer ? '想法' : '笔记'];
    final tab = state.contentsTab.clamp(0, titles.length - 1);

    final searchField = Padding(
      padding: const EdgeInsets.fromLTRB(
        GtSpacing.s5,
        GtSpacing.s3,
        GtSpacing.s5,
        GtSpacing.s2,
      ),
      child: TextField(
        controller: _searchController,
        onChanged: (_) => setState(() {}),
        style: GtText.body(colors.textPrimary).copyWith(fontSize: 13),
        decoration: InputDecoration(
          hintText: switch (state.contentsTab) {
            0 => '搜索章节',
            1 => '搜索书签',
            _ => inDrawer ? '搜索章节或想法' : '搜索章节或笔记',
          },
          hintStyle: GtText.body(colors.textMuted).copyWith(fontSize: 13),
          prefixIcon: Padding(
            padding: const EdgeInsets.only(left: 12, right: 8),
            child: GtIcon(GtIcons.search, size: 16, color: colors.textMuted),
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
          filled: true,
          fillColor: Color.lerp(
            ReaderSheet.backgroundOf(context),
            colors.textPrimary,
            .045,
          ),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: GtSpacing.s3,
            vertical: GtSpacing.s2 + 2,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(GtRadius.control),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.borderSubtle)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Row(
                      children: [
                        for (final (index, title) in titles.indexed)
                          _tab(context, index, title, selected: tab == index),
                      ],
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final tabWidth = constraints.maxWidth / titles.length;
                          final lineWidth = inDrawer
                              ? (tabWidth - 8).clamp(0.0, 64.0)
                              : 64.0;
                          return ValueListenableBuilder<double>(
                            valueListenable: _tabPosition,
                            builder: (_, position, _) {
                              // 直接跟随已有翻页位置，手指反向或取消时指示线一起收回。
                              final distance = (position - position.round())
                                  .abs();
                              final stretch =
                                  MediaQuery.disableAnimationsOf(context)
                                  ? 0.0
                                  : lineWidth * .42 * distance * (1 - distance);
                              return SizedBox(
                                height: 3,
                                child: Stack(
                                  children: [
                                    Positioned(
                                      left:
                                          tabWidth * position +
                                          (tabWidth - lineWidth) / 2 -
                                          stretch,
                                      width: lineWidth + 2 * stretch,
                                      height: 3,
                                      child: ColoredBox(
                                        key: const Key(
                                          'contents-tab-indicator',
                                        ),
                                        color: colors.actionPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              ?widget.pinButton,
            ],
          ),
        ),
        // 搜索框留在横滑区域外，目录列表与书签切换时只更新提示文字。
        if (textTools || (pictures && (_pictureList || tab == 1))) searchField,
        Flexible(
          child: Focus(
            focusNode: widget.listFocus,
            canRequestFocus: widget.listFocus != null,
            child: ContentsScrollArea(
              child: ContentsPager(
                key: _pagerKey,
                index: tab,
                onChanged: vm.setContentsTab,
                onPositionChanged: (position) => _tabPosition.value = position,
                children: [
                  if (pictures)
                    PictureTocTab(
                      bookId: widget.bookId,
                      onJumped: widget.onJumped,
                      query: _searchController.text,
                      onListChanged: (show) =>
                          setState(() => _pictureList = show),
                    )
                  else if (pdf)
                    PdfTocTab(bookId: widget.bookId)
                  else
                    TocTab(
                      bookId: widget.bookId,
                      query: _searchController.text,
                      onJumped: widget.onJumped,
                    ),
                  BookmarkTab(
                    onJumped: widget.onJumped,
                    bookId: widget.bookId,
                    query: _searchController.text,
                  ),
                  if (textTools)
                    BookNotesTab(
                      onJumped: widget.onJumped,
                      bookId: widget.bookId,
                      query: _searchController.text,
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    return inDrawer
        ? content
        : ReaderSheet(
            title: titles[tab],
            maxHeightFactor: readerUsesDesktopPanels ? 1 : 0.85,
            onClose: vm.closePanel,
            child: content,
          );
  }

  Widget _tab(
    BuildContext context,
    int index,
    String label, {
    required bool selected,
  }) {
    final colors = context.gtColors;
    return Expanded(
      child: GtButton.raw(
        onPressed: () {
          ContentsPager.select(_pagerKey, index);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: GtSpacing.s3),
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                height: 1.35,
                fontWeight: FontWeight.w400,
                color: selected ? colors.actionPrimary : colors.textSecondary,
              ),
            ),
            const SizedBox(height: GtSpacing.s2),
            const SizedBox(height: 3),
          ],
        ),
      ),
    );
  }
}
