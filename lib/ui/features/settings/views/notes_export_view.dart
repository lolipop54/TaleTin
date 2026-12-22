import 'package:taletin/ui/core/widgets/gt_app_bar.dart';
import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../../../../data/services/notes_export.dart';
import '../../../../app/di/book_group_providers.dart';
import '../../../../platform/channels/private_auth.dart';
import '../../bookshelf/widgets/private_pin.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/models/annotation_query.dart';
import '../../achievements/view_models/notes_providers.dart';
import '../view_models/notes_export_view_model.dart';
import '../widgets/windows_settings_layout.dart';
import '../../../core/theme/gt_tokens.dart';

class NotesExportView extends ConsumerStatefulWidget {
  const NotesExportView({super.key});
  @override
  ConsumerState<NotesExportView> createState() => _NotesExportViewState();
}

class _NotesExportViewState extends ConsumerState<NotesExportView> {
  String _book = '';
  NoteExportFormat _format = NoteExportFormat.markdown;
  @override
  Widget build(BuildContext context) {
    final books = ref.watch(annotatedBooksProvider);
    final privateBooks =
        books.value?.where((b) => b.isPrivate).toList() ??
        const <AnnotatedBook>[];
    final state = ref.watch(notesExportProvider);
    final vm = ref.read(notesExportProvider.notifier);
    const menuOverlay = OverlayChildLocation.rootOverlay;
    final page = PopScope(
      canPop: !state.busy,
      child: Scaffold(
        appBar: GtAppBar.settings(title: const Text('导出阅读笔记')),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(GtSpacing.s5),
            child: books.value == null
                ? Center(
                    child: Text(
                      books.hasError ? '笔记书籍读取失败：${books.error}' : '正在读取笔记书籍…',
                    ),
                  )
                : ListView(
                    children: [
                      FSelect<String>.rich(
                        label: const Text('导出范围'),
                        contentOverlayLocation: menuOverlay,
                        enabled: !state.busy,
                        control: FSelectControl.lifted(
                          value: _book,
                          onChange: (value) => setState(() => _book = value!),
                        ),
                        format: (id) => id.isEmpty
                            ? '全部书籍'
                            : id == '@private'
                            ? '隐私书籍'
                            : _bookLabel(
                                books.value!.firstWhere((b) => b.id == id),
                              ),
                        children: [
                          const FSelectItem(title: Text('全部书籍'), value: ''),
                          if (privateBooks.isNotEmpty)
                            const FSelectItem(
                              title: Text('隐私书籍'),
                              value: '@private',
                            ),
                          for (final book in books.value!.where(
                            (b) => !b.isPrivate,
                          ))
                            FSelectItem(
                              value: book.id,
                              title: Text(
                                _bookLabel(book),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: GtSpacing.s5),
                      FSelect<NoteExportFormat>(
                        label: const Text('文件格式'),
                        contentOverlayLocation: menuOverlay,
                        enabled: !state.busy,
                        control: FSelectControl.lifted(
                          value: _format,
                          onChange: (value) => setState(() => _format = value!),
                        ),
                        items: const {
                          'Markdown · 方便阅读': NoteExportFormat.markdown,
                          'JSON · 保留结构化数据': NoteExportFormat.json,
                        },
                      ),
                      const SizedBox(height: GtSpacing.s2),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: GtSpacing.s4,
                        ),
                        child: Text(state.message),
                      ),
                      const SizedBox(height: GtSpacing.s2),
                      GtButton.filled(
                        onPressed: state.busy
                            ? null
                            : () async {
                                var id = _book;
                                if (privateBooks.isNotEmpty &&
                                    (id.isEmpty || id == '@private')) {
                                  final group = await ref
                                      .read(bookGroupRepositoryProvider)
                                      .privateGroup();
                                  if (!context.mounted ||
                                      !await verifyPrivate(
                                        context,
                                        ref,
                                        group.name,
                                      ) ||
                                      !context.mounted) {
                                    return;
                                  }
                                  if (id == '@private') {
                                    final selected = await _selectPrivate(
                                      group.name,
                                      privateBooks,
                                    );
                                    if (selected == null || !context.mounted) {
                                      return;
                                    }
                                    id = selected;
                                  }
                                }
                                if (id == '@private') return;
                                await vm.export(
                                  _format,
                                  id.isEmpty ? null : id,
                                );
                              },
                        child: const Text('选择位置并导出'),
                      ),
                      if (state.busy)
                        GtButton(
                          onPressed: vm.cancel,
                          child: const Text('取消操作'),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
    // 设置子页提供的是面板尺寸。Forui 根据屏幕坐标判断菜单是否越界，
    // 这里用窗口实际尺寸，并把菜单画在同一坐标系的根弹出层内。
    return WindowsSettingsPane.contains(context)
        ? MediaQuery.fromView(view: View.of(context), child: page)
        : page;
  }

  // 仅在本次导出授权后展示书名，选择结果不保留在普通设置页。
  Future<String?> _selectPrivate(String name, List<AnnotatedBook> books) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final dialog = DialogRoute<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(name),
        children: [
          for (final b in books)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, b.id),
              child: Text(_bookLabel(b)),
            ),
        ],
      ),
    );
    final lifecycle = AppLifecycleListener(
      onHide: () {
        if (dialog.isActive) navigator.removeRoute(dialog);
      },
    );
    PrivateAuth.request('secure', true).ignore();
    try {
      return await navigator.push(dialog);
    } finally {
      lifecycle.dispose();
      PrivateAuth.request('secure', false).ignore();
    }
  }

  String _bookLabel(AnnotatedBook book) =>
      '${book.title}${book.status == BookStatus.removed ? '（原书已移除）' : ''}';
}
