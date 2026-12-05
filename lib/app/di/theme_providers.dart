import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/repositories/app_theme_repository.dart';
import '../../data/repositories/drift_app_theme_repository.dart';
import 'app_providers.dart';

final appThemeRepositoryProvider = Provider<AppThemeRepository>(
  (ref) => DriftAppThemeRepository(ref.watch(appDatabaseProvider)),
);
final initialAppThemeProvider = Provider<AppThemeMode>(
  (ref) => AppThemeMode.system,
);
final appThemeProvider = NotifierProvider<AppThemeNotifier, AppThemeMode>(
  AppThemeNotifier.new,
);

class AppThemeNotifier extends Notifier<AppThemeMode> {
  bool _saving = false;
  @override
  AppThemeMode build() => ref.watch(initialAppThemeProvider);

  Future<void> select(AppThemeMode mode) async {
    if (_saving) return;
    _saving = true;
    try {
      // 写入成功才换主题，磁盘失败时保留原画面。
      await ref.read(appThemeRepositoryProvider).save(mode);
      if (ref.mounted) state = mode;
    } finally {
      _saving = false;
    }
  }
}

/// 阅读器会覆盖自身的 Theme.brightness，因此自定义纸色要从应用外观解析。
final appDarkAppearanceProvider = Provider<bool>((ref) {
  final mode = ref.watch(appThemeProvider);
  if (mode != AppThemeMode.system) return mode == AppThemeMode.dark;
  final binding = WidgetsBinding.instance;
  final observer = _BrightnessObserver(ref.invalidateSelf);
  binding.addObserver(observer);
  ref.onDispose(() => binding.removeObserver(observer));
  return binding.platformDispatcher.platformBrightness == Brightness.dark;
});

class _BrightnessObserver extends WidgetsBindingObserver {
  _BrightnessObserver(this.changed);
  final VoidCallback changed;
  @override
  void didChangePlatformBrightness() => changed();
}
