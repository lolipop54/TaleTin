import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../data/cloud/cloud_store.dart';
import '../../../data/cloud/downloads.dart';
import '../../../data/cloud/opds/opds_source.dart';
import '../../../data/cloud/remote_file.dart';
import '../../../domain/models/book.dart';
import '../../../domain/models/opds_catalog.dart';
import '../../core/theme/gt_tokens.dart';
import '../../core/widgets/book_cover.dart';
import '../../core/widgets/gt_button.dart';
import '../../core/widgets/gt_dialog_action.dart';
import '../../core/widgets/gt_icon.dart';
import '../bookshelf/widgets/bookshelf_widgets.dart' show BookTile;
import 'opds_model.dart';

part 'opds_catalog_view.dart';
part 'opds_detail_view.dart';

typedef OpdsChoice = ({Book book, RemoteEntry? entry, String? image});

class OpdsView extends StatefulWidget {
  const OpdsView({
    super.key,
    required this.browser,
    required this.home,
    required this.showTasks,
    required this.link,
    required this.onChoose,
    this.saveCover,
  });
  final OpdsModel browser;
  final VoidCallback home, showTasks;
  final Future<Book> Function(CloudAccount, RemoteEntry) link;
  final Future<void> Function(String, String, Uint8List)? saveCover;
  final ValueChanged<OpdsChoice> onChoose;

  @override
  State<OpdsView> createState() => _OpdsViewState();
}

class _OpdsViewState extends State<OpdsView> {
  OpdsModel get model => widget.browser;
  final search = TextEditingController();
  late OpdsPage shown;
  bool saving = false;
  bool asking = false;
  String? failure;
  CloudDownload? job;
  int _intent = 0;

  @override
  void initState() {
    super.initState();
    shown = model.page;
    search.text = shown.query;
    model.addListener(_syncPage);
  }

  void _syncPage() {
    final next = model.page;
    if (next == shown) return;
    shown = next;
    if (search.text != next.query) search.text = next.query;
  }

  @override
  void dispose() {
    _intent++;
    model.removeListener(_syncPage);
    search.dispose();
    super.dispose();
  }

  void _back() {
    if (saving && job == null && !model.probing) return;
    if (model.probing) model.cancelProbe();
    FocusScope.of(context).unfocus();
    setState(() {
      _intent++;
      failure = null;
      job = null;
      saving = false;
    });
    if (!model.back()) {
      widget.home();
      return;
    }
  }

  Future<void> _open(
    OpdsEntry entry, {
    required bool online,
    bool update = false,
  }) async {
    if (saving) return;
    final intent = ++_intent;
    setState(() {
      saving = true;
      failure = null;
    });
    try {
      if (online) {
        try {
          entry = await model.checkOnline(entry);
        } on NoRange {
          if (!mounted || intent != _intent) return;
          final pages = entry.file.format.isImageArchive
              ? entry.bookInfo.files.where((file) => file.streaming).firstOrNull
              : null;
          if (pages != null) {
            entry = OpdsEntry(entry.bookInfo, pages);
          } else if (!model.downloaded(entry.bookInfo, entry.file)) {
            // 此时网络探测已结束，等待用户选择时停止后台的进度动画。
            setState(() => asking = true);
            final download = await _askDownload();
            if (!mounted || intent != _intent) return;
            setState(() => asking = false);
            if (download != true) return;
            online = false;
          } else {
            online = false;
          }
        }
      }
      if (!mounted || intent != _intent) return;
      if (online) {
        final item = await widget.link(model.account, entry);
        if (!mounted || intent != _intent) return;
        final image = model.cachedCover(entry.bookInfo);
        if (image != null && item.coverPath == null) {
          unawaited(widget.saveCover?.call(item.id, item.sourceHash, image));
        }
        widget.onChoose((book: item, entry: entry, image: null));
      } else if (!update && model.downloaded(entry.bookInfo, entry.file)) {
        final local = await model.localCopy(entry);
        if (!mounted || intent != _intent) return;
        if (local == null) throw const CloudError('本地书不可用，请重新下载');
        widget.onChoose((book: local, entry: null, image: null));
      } else {
        final task = model.downloads.start(model.account, entry);
        setState(() => job = task);
        final local = await task.completed;
        if (!mounted || intent != _intent) return;
        if (task.error != null) throw CloudError(task.error!);
        if (local != null) {
          widget.onChoose((book: local, entry: null, image: null));
        }
      }
    } catch (e) {
      if (mounted && _intent == intent) {
        setState(() => failure = cloudMessage(e));
      }
    } finally {
      if (mounted && _intent == intent) {
        setState(() {
          job = null;
          saving = false;
        });
      }
    }
  }

  Future<bool?> _askDownload() => showDialog<bool>(
    context: context,
    builder: (context) => GtDialog(
      kind: GtDialogKind.download,
      title: const Text('服务器不支持按需读取，下载到本地？'),
      actions: [
        GtDialogAction(
          label: '取消',
          onPressed: () => Navigator.pop(context, false),
        ),
        GtDialogAction(
          label: '下载到本地',
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
    ),
  );

  Future<void> _filters() async {
    final page = model.page;
    final choice = await showModalBottomSheet<Uri>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      backgroundColor: context.gtColors.canvas,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheet) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          for (final group in page.first.filters) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(
                group.title,
                style: TextStyle(color: sheet.gtColors.textSecondary),
              ),
            ),
            for (final option in group.options)
              ListTile(
                title: Text(option.title),
                trailing: option.active
                    ? GtIcon(GtIcons.check, color: sheet.gtColors.actionPrimary)
                    : option.count == null
                    ? null
                    : Text('${option.count}'),
                onTap: () => Navigator.pop(sheet, option.url),
              ),
          ],
        ],
      ),
    );
    if (mounted && page == model.page && choice != null) {
      await model.browse(choice);
    }
  }

  Future<void> _search(String value) async {
    if (value.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    await model.search(value.trim());
  }

  Future<void> _chooseField(OpdsPage page) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      backgroundColor: context.gtColors.canvas,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheet) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          for (final option in page.fields.entries)
            ListTile(
              title: Text(option.value),
              trailing: option.key == page.queryField
                  ? GtIcon(GtIcons.check, color: sheet.gtColors.actionPrimary)
                  : null,
              onTap: () => Navigator.pop(sheet, option.key ?? ''),
            ),
        ],
      ),
    );
    if (mounted && model.page == page && selected != null) {
      setState(() => page.queryField = selected.isEmpty ? null : selected);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final colors = context.gtColors;
      final page = model.page;
      final detail = model.detail;
      final title = page.title.isEmpty ? model.account.label : page.title;
      final error = failure ?? model.error;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _back();
        },
        child: Scaffold(
          backgroundColor: colors.canvas,
          appBar: AppBar(
            scrolledUnderElevation: 0,
            backgroundColor: colors.canvas,
            leading: _icon(GtIcons.cloudBack, '返回', _back),
            titleSpacing: 0,
            title: Text(
              detail == null ? title : '书籍详情',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (detail == null) ...[
                if (page.focus == null)
                  _icon(
                    model.favorite
                        ? GtIcons.cloudStarFilled
                        : GtIcons.cloudStar,
                    '收藏目录',
                    model.loading ? null : model.favoritePage,
                    shift: 7,
                  ),
                _icon(
                  GtIcons.cloudRefresh,
                  '刷新',
                  model.loading
                      ? null
                      : () => model.browse(page.first.url, refresh: true),
                ),
              ],
              _icon(
                GtIcons.cloudDownloadSmall,
                '下载任务',
                saving && job == null ? null : widget.showTasks,
                shift: detail == null ? -7 : 0,
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (detail == null) _tools(page),
                SizedBox(
                  height: 2,
                  child: model.loading || saving && job == null && !asking
                      ? const LinearProgressIndicator()
                      : null,
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            error,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: colors.danger),
                          ),
                        ),
                        if (failure == null && model.retry != null)
                          GtButton(
                            onPressed: model.retry,
                            child: const Text('重试'),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: detail == null
                      ? _Catalog(key: ObjectKey(page), model: model)
                      : _Detail(
                          model: model,
                          book: detail,
                          busy: saving,
                          job: job,
                          open: _open,
                          select: (file) {
                            setState(() => failure = null);
                            model.select(file);
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _tools(OpdsPage page) {
    final hasBooks = page.sections.any(
      (s) =>
          s.books.isNotEmpty ||
          s.navigation.any((link) => link.thumbnail != null),
    );
    final canSearch = page.search != null && page.fields.isNotEmpty;
    if (!canSearch && !hasBooks && page.first.filters.isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = context.gtColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 2, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: !canSearch
                ? Text(
                    page.first.total == null ? '' : '${page.first.total} 项',
                    style: TextStyle(color: colors.textSecondary),
                  )
                : TextField(
                    controller: search,
                    onSubmitted: _search,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText:
                          page.fields.length == 1 && page.queryField != null
                          ? '搜索${page.fields[page.queryField]}'
                          : '搜索书库',
                      filled: true,
                      fillColor: colors.surface,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      border: OutlineInputBorder(
                        borderSide: BorderSide.none,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      prefixIcon: _icon(
                        GtIcons.search,
                        '搜索',
                        () => _search(search.text),
                      ),
                      suffixIcon: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: search,
                        builder: (_, value, _) => value.text.isEmpty
                            ? const SizedBox.shrink()
                            : _icon(GtIcons.close, '清空', search.clear),
                      ),
                    ),
                  ),
          ),
          if (page.fields.length > 1)
            GtButton(
              onPressed: () => _chooseField(page),
              child: Text(page.fields[page.queryField] ?? '综合'),
            ),
          if (page.first.filters.isNotEmpty)
            _icon(GtIcons.filter, '排序和筛选', _filters),
          if (hasBooks)
            _icon(
              model.grid ? GtIcons.list : GtIcons.grid,
              model.grid ? '列表' : '网格',
              model.toggleGrid,
            ),
        ],
      ),
    );
  }

  Widget _icon(
    String icon,
    String name,
    VoidCallback? tap, {
    double shift = 0,
  }) => Semantics(
    label: name,
    button: true,
    child: GtButton.icon(
      onPressed: tap,
      style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.padded),
      icon: Transform.translate(
        offset: Offset(shift, 0),
        child: GtIcon(icon, size: 22, color: context.gtColors.textPrimary),
      ),
    ),
  );
}
