import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/gt_expandable_search.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_icon.dart';
import '../view_models/bookshelf_view_model.dart';
import '../../../core/widgets/gt_round_action_button.dart';
import '../../../core/widgets/main_page_heading.dart';
import 'shelf_more_menu.dart';

/// 标题与搜索保持同一个生命周期，进入多选只替换标题行。
class ShelfHeader extends ConsumerStatefulWidget {
  const ShelfHeader({
    super.key,
    required this.height,
    required this.onImport,
    this.selectionHeader,
  });

  final double height;
  final VoidCallback onImport;
  final Widget? selectionHeader;

  @override
  ConsumerState<ShelfHeader> createState() => _ShelfHeaderState();
}

class _ShelfHeaderState extends ConsumerState<ShelfHeader>
    with SingleTickerProviderStateMixin, GtExpandableSearch<ShelfHeader> {
  @override
  String get searchKey => 'shelf-search';
  @override
  String get searchHint => '搜索本地书籍';
  @override
  String get initialSearchText => ref.read(bookshelfProvider).query;
  @override
  void onSearchChanged(String value) =>
      ref.read(bookshelfProvider.notifier).setQuery(value);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          key: const ValueKey('shelf-header'),
          height: widget.height,
          child:
              widget.selectionHeader ??
              MainHeaderBackground(
                shelf: true,
                child: LayoutBuilder(builder: _titleRow),
              ),
        ),
        buildSearchField(context),
      ],
    );
  }

  Widget _titleRow(BuildContext context, BoxConstraints constraints) {
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final edge = windows
        ? WindowsMainPageLayout.horizontalInset(constraints.maxWidth)
        : GtSpacing.s5;
    // 标题与另外两页同顶，操作区仍在原位，窄屏仅缩小标题。
    return Padding(
      padding: EdgeInsets.only(left: edge, right: GtSpacing.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: GtSpacing.s5),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: windows
                    ? Text(
                        '书架',
                        style: GtText.mainPageTitle(
                          context.gtColors.textPrimary,
                        ),
                      )
                    : const TaleTinWordmark(),
              ),
            ),
          ),
          const SizedBox(width: GtSpacing.s3),
          Padding(
            padding: EdgeInsets.only(
              top: windows ? GtSpacing.s1 : GtSpacing.s4,
            ),
            child: _actions(),
          ),
        ],
      ),
    );
  }

  Widget _actions() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      buildSearchButton(),
      const SizedBox(width: GtSpacing.s2),
      GtRoundActionButton(
        key: const ValueKey('shelf-import'),
        tooltip: '导入书籍',
        icon: GtIcons.folderPlus,
        onPressed: widget.onImport,
      ),
      const SizedBox(width: GtSpacing.s2),
      const ShelfMoreMenu(),
    ],
  );
}
