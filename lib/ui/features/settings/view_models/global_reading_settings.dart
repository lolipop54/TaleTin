import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../domain/models/reading_settings.dart';
import '../../../../domain/models/custom_reading_theme.dart';
import '../../../../domain/models/reading_theme_ids.dart';
import '../../../core/theme/reading_theme.dart';

final globalSettingsProvider =
    AsyncNotifierProvider<GlobalSettingsNotifier, GlobalReadingPreferences>(
      GlobalSettingsNotifier.new,
    );

/// 所有全局排版入口共用这条写入队列，逐次读取最新值，只改本次选择的字段。
class GlobalSettingsNotifier extends AsyncNotifier<GlobalReadingPreferences> {
  Future<void> _writing = Future.value();
  Future<void> flush() => _writing;
  @override
  Future<GlobalReadingPreferences> build() async {
    final repo = ref.watch(readingSettingsRepositoryProvider);
    // 首页只需要真实保存值；设备字体由字体预览/正文页面按需准备。
    final global = await repo.loadGlobal() ?? kBuiltinReadingSettings;
    return GlobalReadingPreferences(
      typography: global,
      themeId: await repo.loadThemeId(),
      customThemes: await repo.loadCustomThemes(),
    );
  }

  Future<void> change(
    ReadingSettings Function(ReadingSettings) update, {
    Future<void> Function(ReadingSettings)? prepare,
  }) => _enqueue(() async {
    final repo = ref.read(readingSettingsRepositoryProvider);
    final next = update(await repo.loadGlobal() ?? kBuiltinReadingSettings);
    await prepare?.call(next);
    await repo.saveGlobal(next);
    if (ref.mounted) {
      state = AsyncData(
        GlobalReadingPreferences(
          typography: next,
          themeId: await repo.loadThemeId(),
          customThemes: state.requireValue.customThemes,
        ),
      );
    }
  });

  Future<void> theme(String themeId) => _enqueue(() async {
    final repo = ref.read(readingSettingsRepositoryProvider);
    if (themeId.startsWith('custom:') &&
        !state.requireValue.customThemes.any((t) => t.id == themeId)) {
      return;
    }
    await repo.saveThemeId(themeId);
    if (ref.mounted) {
      state = AsyncData(
        GlobalReadingPreferences(
          typography: state.requireValue.typography,
          themeId: legacyReadingThemeIds[themeId] ?? themeId,
          customThemes: state.requireValue.customThemes,
        ),
      );
    }
  });

  Future<void> saveTheme(
    CustomReadingTheme theme, {
    required bool editingExisting,
  }) => _enqueue(() async {
    if (theme.label.trim().isEmpty || ReadingTheme.reservedLabel(theme.label)) {
      throw const FormatException('请使用未被占用的主题名称');
    }
    final current = state.requireValue;
    final themes = await ref
        .read(readingSettingsRepositoryProvider)
        .saveCustomTheme(theme, editingExisting: editingExisting);
    if (ref.mounted) {
      state = AsyncData(
        GlobalReadingPreferences(
          typography: current.typography,
          themeId: current.themeId,
          customThemes: themes,
        ),
      );
    }
  });

  Future<void> removeTheme(String id) => _enqueue(() async {
    final current = state.requireValue;
    final themes = await ref
        .read(readingSettingsRepositoryProvider)
        .removeCustomTheme(id);
    if (ref.mounted) {
      state = AsyncData(
        GlobalReadingPreferences(
          typography: current.typography,
          themeId: current.themeId == id ? null : current.themeId,
          customThemes: themes,
        ),
      );
    }
  });

  /// 与普通设置修改串行，避免删除字体时把刚调整的字号或字重覆盖掉。
  Future<void> resetFontFamily(String family) => _enqueue(() async {
    final repo = ref.read(readingSettingsRepositoryProvider);
    await repo.resetFontFamily(family);
    final current = state.requireValue;
    if (ref.mounted && current.typography.fontFamily == family) {
      state = AsyncData(
        GlobalReadingPreferences(
          typography: current.typography.copyWith(fontFamily: 'sans-serif'),
          themeId: current.themeId,
          customThemes: current.customThemes,
        ),
      );
    }
  });

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _writing.then((_) => action());
    // 单次失败交给界面提示，之后的修改仍然能够重试。
    _writing = operation.catchError((Object _) {});
    return operation;
  }
}

/// 阅读窗口亮度独立于排版保存；所有打开的阅读器订阅同一份值。
typedef ReadingBrightness = ({double? value, double? custom});
final globalBrightnessProvider =
    AsyncNotifierProvider<GlobalBrightnessNotifier, ReadingBrightness>(
      GlobalBrightnessNotifier.new,
    );

class GlobalBrightnessNotifier extends AsyncNotifier<ReadingBrightness> {
  Future<void> _writing = Future.value();
  @override
  Future<ReadingBrightness> build() async {
    final repo = ref.watch(readingSettingsRepositoryProvider);
    return (
      value: await repo.loadBrightness(null),
      custom: await repo.loadCustomBrightness(null),
    );
  }

  Future<void> set(double? value) {
    final action = _writing.then((_) async {
      final repo = ref.read(readingSettingsRepositoryProvider);
      await repo.saveBrightness(null, value);
      final next = (
        value: await repo.loadBrightness(null),
        custom: await repo.loadCustomBrightness(null),
      );
      if (ref.mounted) state = AsyncData(next);
    });
    _writing = action.catchError((Object _) {});
    return action;
  }
}
