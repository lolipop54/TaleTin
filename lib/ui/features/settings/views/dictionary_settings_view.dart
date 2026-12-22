import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/services/dictionary_library.dart';
import '../../../../domain/services/local_book_files.dart';
import '../../../../platform/channels/windows_document_platform.dart';
import '../../../core/widgets/gt_app_bar.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import '../../import/views/local_files_view.dart';

class DictionarySettingsView extends ConsumerStatefulWidget {
  const DictionarySettingsView({super.key});
  @override
  ConsumerState<DictionarySettingsView> createState() =>
      _DictionarySettingsState();
}

class _DictionarySettingsState extends ConsumerState<DictionarySettingsView> {
  bool busy = false;
  final _pending = <String, ({bool enabled, int revision})>{};
  int _revision = 0;

  Future<void> _change(
    Future<void> Function(DictionaryLibrary) action, {
    bool manageFiles = true,
  }) async {
    if (manageFiles) {
      if (busy) return;
      setState(() => busy = true);
    }
    try {
      await action(ref.read(dictionaryLibraryProvider));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '词典操作失败：$error',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        try {
          ref.invalidate(dictionarySourcesProvider);
          await ref.read(dictionarySourcesProvider.future);
        } finally {
          if (mounted && manageFiles) setState(() => busy = false);
        }
      }
    }
  }

  Future<void> _toggle(String id, bool enabled) async {
    // 快速连续点击时，较早的磁盘写入不能覆盖最后一次点击的画面。
    final change = (enabled: enabled, revision: ++_revision);
    setState(() => _pending[id] = change);
    try {
      await _change((store) => store.toggle(id, enabled), manageFiles: false);
    } finally {
      if (mounted && _pending[id] == change) {
        setState(() => _pending.remove(id));
      }
    }
  }

  Future<List<String>> _pick(LocalFilePurpose purpose) async {
    if (Platform.isWindows) {
      return WindowsDocumentPlatform().pickDictionaryPaths(purpose.extensions);
    }
    return await Navigator.of(context, rootNavigator: true).push<List<String>>(
          MaterialPageRoute(builder: (_) => LocalFilesView(purpose: purpose)),
        ) ??
        [];
  }

  Future<void> _import(String language) async {
    final files = await _pick(LocalFilePurpose.dictionaries);
    if (files.isNotEmpty && mounted) {
      await _change((store) => store.importFiles(language, files));
    }
  }

  Future<void> _manage(DictionarySource source, String action) async {
    if (action == 'resources') {
      final files = await _pick(LocalFilePurpose.dictionaryResources);
      if (files.isNotEmpty && mounted) {
        await _change((store) => store.addResources(source, files));
      }
      return;
    }
    if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => GtDialog(
          kind: GtDialogKind.delete,
          title: const Text('删除词典？'),
          content: Text('删除「${source.name}」的导入副本。'),
          actions: [
            GtDialogAction(label: '取消', onPressed: () => Navigator.pop(ctx)),
            GtDialogAction(
              label: '删除',
              role: GtDialogActionRole.danger,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        await _change((store) => store.remove(source.id));
      }
      return;
    }
    var name = source.name;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => GtDialog(
        kind: GtDialogKind.edit,
        title: const Text('重命名词典'),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          onChanged: (v) => name = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          GtDialogAction(label: '取消', onPressed: () => Navigator.pop(ctx)),
          GtDialogAction(
            label: '保存',
            role: GtDialogActionRole.primary,
            onPressed: () => Navigator.pop(ctx, name),
          ),
        ],
      ),
    );
    if (value != null && mounted) {
      await _change((store) => store.rename(source.id, value));
    }
  }

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(dictionarySourcesProvider).value;
    return Scaffold(
      appBar: const GtAppBar.settings(title: Text('自定义词典')),
      body: sources == null
          ? const SizedBox.shrink()
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: [
                for (final language in ['zh', 'en']) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          language == 'zh' ? '中文词典' : '英文词典',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      GtButton.label(
                        onPressed: busy ? null : () => _import(language),
                        icon: Icon(
                          Icons.file_download_outlined,
                          size: 18,
                          color: context.gtColors.actionPrimary,
                        ),
                        label: Text(
                          '导入 MDX',
                          style: TextStyle(
                            color: context.gtColors.actionPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  for (final source in sources.where(
                    (s) => s.language == language,
                  )) ...[
                    Divider(height: 1, color: context.gtColors.borderSubtle),
                    ListTile(
                      key: ValueKey(source.id),
                      contentPadding: EdgeInsets.zero,
                      mouseCursor: SystemMouseCursors.basic,
                      leading: Checkbox(
                        semanticLabel: source.name,
                        mouseCursor: SystemMouseCursors.click,
                        value: _pending[source.id]?.enabled ?? source.enabled,
                        onChanged: (value) => _toggle(source.id, value!),
                      ),
                      title: Text(source.name),
                      trailing: source.directory == null
                          ? null
                          : PopupMenuButton<String>(
                              tooltip: '管理词典',
                              enabled: !busy,
                              onSelected: (action) => _manage(source, action),
                              itemBuilder: (_) => [
                                const PopupMenuItem(
                                  value: 'rename',
                                  child: Text('重命名'),
                                ),
                                const PopupMenuItem(
                                  value: 'resources',
                                  child: Text('添加配套资源'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(
                                    '删除',
                                    style: TextStyle(color: context.gtColors.danger),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                  const SizedBox(height: 24),
                ],
              ],
            ),
    );
  }
}
