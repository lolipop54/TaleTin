import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/local_book_files_provider.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../domain/services/local_book_files.dart';

// 跟随书库而非文件页存活。重开页面复用选择，恢复书库时重新读取。
final localFilesModesProvider =
    AsyncNotifierProvider<
      LocalFilesModes,
      Map<LocalFilePurpose, LocalFilesMode>
    >(LocalFilesModes.new);

class LocalFilesModes
    extends AsyncNotifier<Map<LocalFilePurpose, LocalFilesMode>> {
  @override
  Future<Map<LocalFilePurpose, LocalFilesMode>> build() async {
    try {
      return await ref.watch(localFilesModeRepositoryProvider).load();
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '读取导入模式失败');
      return const {};
    }
  }

  Future<void> _pending = Future.value();

  Future<void> remember(LocalFilePurpose purpose, LocalFilesMode mode) {
    final modes = state.requireValue;
    if ((modes[purpose] ?? LocalFilesMode.smart) == mode) return _pending;
    // 立即退出再进入也按最后一次点击打开。写入按点击顺序完成，不依赖页面销毁。
    state = AsyncData({...modes, purpose: mode});
    final repository = ref.read(localFilesModeRepositoryProvider);
    return _pending = _pending.then((_) async {
      try {
        await repository.save(purpose, mode);
      } catch (error, stack) {
        AppErrors.report(error, stack, operation: '保存导入模式失败');
      }
    });
  }
}
