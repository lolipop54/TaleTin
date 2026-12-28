import 'package:taletin/ui/core/widgets/gt_app_bar.dart';
import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:taletin/ui/core/widgets/gt_dialog_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../domain/use_cases/delete_books.dart' show formatBytes;
import '../../../../platform/channels/system_toast.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../view_models/backup_view_model.dart';
import '../../../../app/di/book_group_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../data/services/backup_snapshot.dart';
import '../../bookshelf/widgets/private_pin.dart';
import '../widgets/settings_progress.dart';

class BackupView extends ConsumerStatefulWidget {
  const BackupView({super.key});
  @override
  ConsumerState<BackupView> createState() => _BackupViewState();
}

class _BackupViewState extends ConsumerState<BackupView> {
  bool _choosing = false;

  Future<void> _save([BackupSnapshot? saved]) async {
    final state = ref.read(backupViewProvider);
    if (_choosing || state.busy) return;
    setState(() => _choosing = true);
    try {
      final vm = ref.read(backupViewProvider.notifier);
      var snapshot = saved ?? state.snapshot!;
      if (snapshot.manifest.storageVersion < 3) {
        await vm.save(snapshot, ordinaryOnly: false);
        return;
      }

      // 格式 3 也可能只剩密码记录。只有快照中仍有隐私书时才询问。
      final info = await snapshot.privacy();
      if (!mounted) return;
      if (!info.hasBooks) {
        await vm.save(snapshot, ordinaryOnly: true);
        return;
      }

      final original = info.password;
      final include = await showDialog<bool>(
        context: context,
        builder: (ctx) => GtDialog(
          kind: GtDialogKind.warning,
          title: Text(original == null ? '隐私分组未设置密码' : '选择备份范围'),
          content: Text(
            original == null
                ? '是否直接导出隐私分组？ZIP 备份未加密，其他工具可以读取其中的原书和笔记。'
                : 'ZIP 备份未加密，其他工具可以读取其中的原书和笔记。',
          ),
          actions: [
            GtDialogAction(
              label: '仅导出普通书籍',
              onPressed: () => Navigator.pop(ctx, false),
            ),
            GtDialogAction(
              label: original == null ? '直接导出全部' : '包含隐私分组',
              onPressed: () => Navigator.pop(ctx, true),
            ),
            GtDialogAction(label: '取消', onPressed: () => Navigator.pop(ctx)),
          ],
        ),
      );
      if (!mounted || include == null) return;
      if (include && original != null) {
        final password = ref.read(privatePasswordProvider);
        final current = await password.read();
        if (!mounted) return;
        final different = original['salt'] != current?['salt'];
        final group = await ref
            .read(bookGroupRepositoryProvider)
            .privateGroup();
        if (!mounted) return;
        final verified = await verifyPrivate(
          context,
          ref,
          different ? '快照原分组密码' : group.name,
          saved: different ? original : null,
        );
        if (!mounted || !verified) return;
        // 使用找回密码时只允许导出重新准备成功的快照。取消不算错误，
        // 但也绝不能拿重新准备前的旧书库继续打包。
        if (saved == null &&
            !different &&
            original['salt'] != (await password.read())?['salt']) {
          if (!mounted) return;
          final refreshed = await vm.prepare();
          if (!mounted || refreshed == null) return;
          snapshot = refreshed;
        }
      }
      await vm.save(snapshot, ordinaryOnly: !include);
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '确认备份范围失败');
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(backupViewProvider);
    final vm = ref.read(backupViewProvider.notifier);
    final manifest = state.snapshot?.manifest;
    final locked = state.busy || _choosing;
    final saved = ref.watch(savedBackupsProvider);
    final c = context.gtColors;
    // 操作结果用短提示，不在按钮之间临时插入文字。
    ref.listen(backupViewProvider, (previous, next) {
      // 失败由统一诊断入口提示，不能让普通结果Toast覆盖带编号的错误Toast。
      if (previous?.busy == true &&
          !next.busy &&
          !next.failed &&
          next.message.isNotEmpty) {
        SystemToast.show(next.message).ignore();
      }
    });
    Widget card(Widget child) => Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(GtRadius.card),
        border: Border.all(color: c.borderSubtle),
      ),
      child: child,
    );
    return PopScope(
      canPop: !state.busy,
      child: Scaffold(
        appBar: GtAppBar.settings(title: const Text('导出备份')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                '备份书籍、笔记、阅读进度、统计、成就和设置。恢复数据前会自动保留一份当前书库快照。',
                style: GtText.body(c.textSecondary),
              ),
              const SizedBox(height: 16),
              card(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('书库备份', style: GtText.sectionTitle(c.textPrimary)),
                    const SizedBox(height: 12),
                    if (manifest != null) ...[
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          Text(
                            '${manifest.bookCount} 本书',
                            style: GtText.sectionTitle(c.textPrimary),
                          ),
                          Text(
                            formatBytes(manifest.totalBytes),
                            style: GtText.body(c.textSecondary),
                          ),
                        ],
                      ),
                      Text(
                        manifest.createdAt
                            .toLocal()
                            .toString()
                            .split('.')
                            .first,
                        style: GtText.caption(c.textSecondary),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (state.busy) ...[
                      SettingsProgress(
                        label: state.message,
                        fraction: state.total > 0
                            ? state.done / state.total
                            : null,
                      ),
                      const SizedBox(height: 12),
                    ],
                    GtButton.outlined(
                      onPressed: locked ? null : vm.prepare,
                      child: Text(manifest == null ? '准备备份' : '重新准备备份'),
                    ),
                    const SizedBox(height: 8),
                    GtButton.filled(
                      onPressed: locked || manifest == null ? null : _save,
                      child: const Text('选择位置并保存'),
                    ),
                    if (state.busy && state.canCancel)
                      GtButton(onPressed: vm.cancel, child: const Text('取消操作')),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              card(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('恢复前自动快照', style: GtText.sectionTitle(c.textPrimary)),
                    const SizedBox(height: 8),
                    if (saved.hasError)
                      GtButton(
                        onPressed: () => ref.invalidate(savedBackupsProvider),
                        child: const Text('读取失败，点击重试'),
                      ),
                    if (saved.value case final snapshots?) ...[
                      if (snapshots.isEmpty)
                        Text('暂无快照', style: GtText.body(c.textMuted)),
                      for (final snapshot in snapshots)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            snapshot.manifest.createdAt
                                .toLocal()
                                .toString()
                                .split('.')
                                .first,
                            style: GtText.body(c.textPrimary)
                                .copyWith(fontSize: 13),
                          ),
                          subtitle: Text(
                            '${snapshot.bookCount} 本书 · ${formatBytes(snapshot.manifest.totalBytes)}',
                            style: GtText.caption(c.textSecondary),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GtButton(
                                onPressed: locked
                                    ? null
                                    : () => _save(snapshot),
                                child: const Text('导出'),
                              ),
                              GtButton(
                                style: TextButton.styleFrom(
                                  foregroundColor: c.danger,
                                ),
                                onPressed: locked
                                    ? null
                                    : () async {
                                        final accepted = await showDialog<bool>(
                                          context: context,
                                          builder: (context) => GtDialog(
                                            kind: GtDialogKind.delete,
                                            title: const Text('删除这份自动快照？'),
                                            content: const Text(
                                              '删除后无法再导出或用它恢复。当前书库和其它快照不受影响。',
                                            ),
                                            actions: [
                                              GtDialogAction(
                                                onPressed: () => Navigator.pop(
                                                  context,
                                                  false,
                                                ),
                                                label: '取消',
                                              ),
                                              GtDialogAction(
                                                role: GtDialogActionRole.danger,
                                                onPressed: () => Navigator.pop(
                                                  context,
                                                  true,
                                                ),
                                                label: '删除',
                                              ),
                                            ],
                                          ),
                                        );
                                        if (accepted == true &&
                                            context.mounted) {
                                          await vm.deleteSaved(snapshot);
                                        }
                                      },
                                child: const Text('删除'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
