import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/reading_controls_providers.dart';

enum ReadingShortcutAction {
  contents('打开/关闭目录', LogicalKeyboardKey.keyM),
  listening('开始/暂停听书', LogicalKeyboardKey.keyT),
  automatic('开始/停止自动阅读', LogicalKeyboardKey.keyZ),
  previousPage('上一页', LogicalKeyboardKey.arrowLeft),
  nextPage('下一页', LogicalKeyboardKey.arrowRight),
  scrollUp('向上滚动一屏', LogicalKeyboardKey.arrowUp),
  scrollDown('向下滚动一屏', LogicalKeyboardKey.arrowDown),
  exit('退出阅读', LogicalKeyboardKey.escape);

  const ReadingShortcutAction(this.label, this.defaultKey);

  final String label;
  final LogicalKeyboardKey defaultKey;
}

final readingShortcutsProvider = Provider<ReadingShortcuts>((ref) {
  final saved = ref.watch(
    readingControlsProvider.select((state) => state.value?.desktopShortcuts),
  );
  return ReadingShortcuts.fromPreference(saved ?? const {});
});

class ReadingShortcuts {
  ReadingShortcuts._(this._keys)
    : _actions = {for (final entry in _keys.entries) entry.value: entry.key};

  factory ReadingShortcuts.fromPreference(Map<String, int> saved) {
    if (saved.isEmpty) return defaults;
    final keys = {
      for (final action in ReadingShortcutAction.values)
        action: _readKey(saved[action.name]) ?? action.defaultKey,
    };
    return keys.values.toSet().length == keys.length
        ? ReadingShortcuts._(keys)
        : defaults;
  }

  static final defaults = ReadingShortcuts._({
    for (final action in ReadingShortcutAction.values)
      action: action.defaultKey,
  });
  static final _otherKeys = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
  };

  // 同一键位可能随 Num Lock 上报为数字或方向键，两种回车也可能同名。
  // 用实际键位识别小键盘，再沿用原有的逻辑键编号保存设置。
  static final _numpadKeys = {
    PhysicalKeyboardKey.numpad0: (LogicalKeyboardKey.numpad0, '小键盘 0'),
    PhysicalKeyboardKey.numpad1: (LogicalKeyboardKey.numpad1, '小键盘 1'),
    PhysicalKeyboardKey.numpad2: (LogicalKeyboardKey.numpad2, '小键盘 2'),
    PhysicalKeyboardKey.numpad3: (LogicalKeyboardKey.numpad3, '小键盘 3'),
    PhysicalKeyboardKey.numpad4: (LogicalKeyboardKey.numpad4, '小键盘 4'),
    PhysicalKeyboardKey.numpad5: (LogicalKeyboardKey.numpad5, '小键盘 5'),
    PhysicalKeyboardKey.numpad6: (LogicalKeyboardKey.numpad6, '小键盘 6'),
    PhysicalKeyboardKey.numpad7: (LogicalKeyboardKey.numpad7, '小键盘 7'),
    PhysicalKeyboardKey.numpad8: (LogicalKeyboardKey.numpad8, '小键盘 8'),
    PhysicalKeyboardKey.numpad9: (LogicalKeyboardKey.numpad9, '小键盘 9'),
    PhysicalKeyboardKey.numpadAdd: (LogicalKeyboardKey.numpadAdd, '小键盘 +'),
    PhysicalKeyboardKey.numpadSubtract: (
      LogicalKeyboardKey.numpadSubtract,
      '小键盘 -',
    ),
    PhysicalKeyboardKey.numpadMultiply: (
      LogicalKeyboardKey.numpadMultiply,
      '小键盘 *',
    ),
    PhysicalKeyboardKey.numpadDivide: (
      LogicalKeyboardKey.numpadDivide,
      '小键盘 /',
    ),
    PhysicalKeyboardKey.numpadDecimal: (
      LogicalKeyboardKey.numpadDecimal,
      '小键盘 .',
    ),
    PhysicalKeyboardKey.numpadEnter: (LogicalKeyboardKey.numpadEnter, '小键盘回车'),
    PhysicalKeyboardKey.numpadEqual: (LogicalKeyboardKey.numpadEqual, '小键盘 ='),
    PhysicalKeyboardKey.numpadComma: (LogicalKeyboardKey.numpadComma, '小键盘 ,'),
  };
  static final _numpadLabels = {
    for (final (key, label) in _numpadKeys.values) key: label,
  };

  static LogicalKeyboardKey keyForEvent(KeyEvent event) =>
      _numpadKeys[event.physicalKey]?.$1 ?? event.logicalKey;

  final Map<ReadingShortcutAction, LogicalKeyboardKey> _keys;
  final Map<LogicalKeyboardKey, ReadingShortcutAction> _actions;

  LogicalKeyboardKey keyFor(ReadingShortcutAction action) => _keys[action]!;
  ReadingShortcutAction? actionFor(LogicalKeyboardKey key) => _actions[key];

  Map<String, int> withKey(
    ReadingShortcutAction action,
    LogicalKeyboardKey key,
  ) {
    final owner = actionFor(key);
    if (owner != null && owner != action) throw ReadingShortcutConflict(owner);
    final keys = {..._keys, action: key};
    return {
      for (final entry in keys.entries)
        if (entry.value != entry.key.defaultKey)
          entry.key.name: entry.value.keyId,
    };
  }

  static LogicalKeyboardKey? _readKey(int? id) {
    final key = id == null ? null : LogicalKeyboardKey.findKeyByKeyId(id);
    return key != null && canAssign(key) ? key : null;
  }

  static bool canAssign(LogicalKeyboardKey key) {
    final id = key.keyId;
    return (id >= LogicalKeyboardKey.keyA.keyId &&
            id <= LogicalKeyboardKey.keyZ.keyId) ||
        (id >= LogicalKeyboardKey.digit0.keyId &&
            id <= LogicalKeyboardKey.digit9.keyId) ||
        (id >= LogicalKeyboardKey.f1.keyId &&
            id <= LogicalKeyboardKey.f12.keyId) ||
        _otherKeys.contains(key) ||
        _numpadLabels.containsKey(key);
  }

  static String keyLabel(LogicalKeyboardKey key) => switch (key) {
    LogicalKeyboardKey.arrowLeft => '←',
    LogicalKeyboardKey.arrowRight => '→',
    LogicalKeyboardKey.arrowUp => '↑',
    LogicalKeyboardKey.arrowDown => '↓',
    LogicalKeyboardKey.escape => 'ESC',
    LogicalKeyboardKey.space => '空格',
    LogicalKeyboardKey.pageUp => 'PAGE UP',
    LogicalKeyboardKey.pageDown => 'PAGE DOWN',
    _ => _numpadLabels[key] ?? key.keyLabel.toUpperCase(),
  };
}

class ReadingShortcutConflict implements Exception {
  const ReadingShortcutConflict(this.owner);

  final ReadingShortcutAction owner;

  String message(LogicalKeyboardKey key) =>
      '${ReadingShortcuts.keyLabel(key)} 已用于${owner.label}';
}
