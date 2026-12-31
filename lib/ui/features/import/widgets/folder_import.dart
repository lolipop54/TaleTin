import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../core/diagnostics/app_errors.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import '../../../core/widgets/gt_switch.dart';
import '../view_models/folder_import_model.dart';
import 'folder_group_dialog.dart';
import '../view_models/import_view_model.dart';

Future<bool> showFolderImport(
  BuildContext context,
  WidgetRef ref, {
  List<String>? folders,
  List<String> singles = const [],
  List<String> storageRoots = const [],
}) async {
  if (ref.read(importProvider).folderProgress != null) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('请等待本次文件夹导入完成')));
    return false;
  }
  try {
    final paths = folders ?? await FolderImportModel.pick(ref);
    if (!context.mounted || paths.isEmpty) return false;
    final model = FolderImportModel(ref, paths, singles, storageRoots);
    return await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          backgroundColor: context.gtColors.surface,
          builder: (_) => _FolderSheet(model),
        ) ??
        false;
  } catch (e, s) {
    AppErrors.report(e, s, operation: '打开文件夹导入失败');
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开文件夹，请重试')));
    }
    return false;
  }
}

class _FolderSheet extends StatefulWidget {
  const _FolderSheet(this.model);
  final FolderImportModel model;
  @override
  State<_FolderSheet> createState() => _FolderSheetState();
}

class _FolderSheetState extends State<_FolderSheet> {
  FolderImportModel get m => widget.model;
  bool submitting = false;
  @override
  void dispose() {
    m.dispose();
    super.dispose();
  }

  Future<void> _edit(String path) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => FolderGroupDialog(
        initial: m.names[path],
        groups: m.existing,
        validate: m.validate,
      ),
    );
    if (mounted && result != null) {
      m.change(path, result.isEmpty ? null : result);
    }
  }

  Future<void> _submit() async {
    if (submitting) return;
    setState(() => submitting = true);
    try {
      if (m.scan!.books.length > 1000 || m.newCount > 50) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => GtDialog(
            kind: GtDialogKind.warning,
            title: const Text('确认批量导入？'),
            content: Text('共 ${m.scan!.books.length} 本，将新建 ${m.newCount} 个分组。'),
            actions: [
              GtDialogAction(
                label: '返回检查',
                onPressed: () => Navigator.pop(ctx, false),
              ),
              GtDialogAction(
                label: '继续导入',
                role: GtDialogActionRole.primary,
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          ),
        );
        if (!mounted || ok != true) return;
      }
      if (await m.submit() && mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      final scan = m.scan;
      final colors = context.gtColors;
      final paused = m.pause != null;
      final title = m.ready
          ? '确认导入'
          : paused
          ? '文件夹内容较多'
          : m.scanning
          ? '正在扫描文件夹'
          : '按文件夹导入';
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * (m.ready ? .72 : .52),
            child: Column(
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverList.list(
                        children: [
                          if (!m.scanning && !m.ready) ...[
                            Row(
                              children: [
                                const Expanded(child: Text('包含子文件夹')),
                                GtSwitch(
                                  value: m.recursive,
                                  onChanged: (v) =>
                                      setState(() => m.recursive = v),
                                ),
                              ],
                            ),
                            Text(
                              '已选 ${m.folders.length} 个文件夹、${m.singles.length} 本书',
                            ),
                          ],
                          if (m.ready)
                            Row(
                              children: [
                                const Expanded(child: Text('按文件夹自动分组')),
                                GtSwitch(
                                  value: m.grouped,
                                  onChanged: (v) =>
                                      setState(() => m.grouped = v),
                                ),
                              ],
                            ),
                          if (m.scanning && !paused)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: LinearProgressIndicator(),
                            ),
                          if (scan != null) ...[
                            if (!m.ready)
                              Text(
                                '已检查 ${scan.directories} 个目录、${scan.files} 个文件',
                              ),
                            Text(
                              '共 ${scan.books.length} 本 · ${(scan.bytes / 1048576).toStringAsFixed(1)} MB${m.ready && m.grouped ? ' · 新建 ${m.newCount} 个分组' : ''}',
                            ),
                            if (scan.duplicates > 0)
                              Text('已跳过 ${scan.duplicates} 本已导入或正在导入的书'),
                            if (scan.skipped > 0)
                              Text('已跳过 ${scan.skipped} 个根目录、链接或无法读取的项目'),
                            if (scan.tooDeep > 0)
                              Text(
                                '已跳过 ${scan.tooDeep} 个超过 ${scan.maxDepth} 层的目录',
                              ),
                            if (scan.oversized > 0)
                              Text('已跳过 ${scan.oversized} 个超过 2 GiB 的文件'),
                          ],
                          if (m.error != null)
                            Text(
                              m.error!,
                              style: TextStyle(color: colors.danger),
                            ),
                        ],
                      ),
                      if (!m.scanning)
                        SliverList.builder(
                          itemCount: m.ready
                              ? m.paths.length
                              : m.folders.length,
                          itemBuilder: (_, i) {
                            final path = m.ready ? m.paths[i] : m.folders[i];
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                m.ready
                                    ? '${p.basename(path)} · ${scan!.counts[path]} 本'
                                    : p.basename(path),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                path,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: m.ready && m.grouped
                                  ? FolderGroupLabel(m.names[path])
                                  : null,
                              onTap: m.ready && m.grouped
                                  ? () => _edit(path)
                                  : null,
                            );
                          },
                        ),
                    ],
                  ),
                ),
                Row(
                  children: [
                    GtButton(
                      onPressed: () {
                        m.stop();
                        Navigator.pop(context, false);
                      },
                      child: Text(m.scanning ? '取消扫描' : '取消'),
                    ),
                    const Spacer(),
                    if (!m.scanning || paused)
                      GtButton.filled(
                        onPressed: submitting
                            ? null
                            : paused
                            ? () {
                                if (!m.pause!.isCompleted) {
                                  m.pause!.complete(true);
                                }
                              }
                            : m.ready
                            ? _submit
                            : m.start,
                        child: Text(
                          paused
                              ? '继续扫描'
                              : m.ready
                              ? '确认导入'
                              : '开始扫描',
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 只在确认列表中省略长名称，编辑和提交始终使用完整分组名。
class FolderGroupLabel extends StatelessWidget {
  const FolderGroupLabel(this.name, {super.key});

  final String? name;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 108,
    child: Row(
      children: [
        Expanded(
          child: Text(
            name ?? '未分组',
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const Icon(Icons.chevron_right, size: 18),
      ],
    ),
  );
}

class ShelfImportProgress extends ConsumerWidget {
  const ShelfImportProgress({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(importProvider.select((s) => s.batchProgress));
    if (progress == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '正在导入第 ${progress.current} 本 / 共 ${progress.total} 本',
            ),
          ),
          GtButton(
            onPressed: progress.stopping
                ? null
                : () => ref.read(importProvider.notifier).cancelBatch(progress.id),
            child: Text(progress.stopping ? '正在取消' : '取消导入'),
          ),
        ],
      ),
    );
  }
}
