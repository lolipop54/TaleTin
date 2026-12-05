import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/app_database.dart';

/// Sizes are the window frame's dimensions in logical pixels.
class WindowsWindowPlacement {
  const WindowsWindowPlacement._(
    this.width,
    this.height,
    this.maximizedWidth,
    this.maximizedHeight,
  );

  final int width;
  final int height;
  final int? maximizedWidth;
  final int? maximizedHeight;

  bool get maximized => maximizedWidth != null;

  static WindowsWindowPlacement? fromMap(Object? value) {
    if (value is! Map<Object?, Object?>) return null;
    final width = value['width'];
    final height = value['height'];
    if (width is! int || height is! int || !_validSize(width, height)) {
      return null;
    }

    final maximizedWidth = value['maximizedWidth'];
    final maximizedHeight = value['maximizedHeight'];
    if (maximizedWidth is int &&
        maximizedHeight is int &&
        _validSize(maximizedWidth, maximizedHeight)) {
      return WindowsWindowPlacement._(
        width,
        height,
        maximizedWidth,
        maximizedHeight,
      );
    }
    return WindowsWindowPlacement._(width, height, null, null);
  }

  static bool _validSize(int width, int height) =>
      width > 0 && height > 0 && width <= 32767 && height <= 32767;

  bool hasSameWindowSize(WindowsWindowPlacement other) =>
      width == other.width &&
      height == other.height &&
      maximized == other.maximized;

  Map<String, int> toMap() => {
    'width': width,
    'height': height,
    'maximizedWidth': ?maximizedWidth,
    'maximizedHeight': ?maximizedHeight,
  };
}

class DriftWindowsWindowRepository {
  const DriftWindowsWindowRepository(this._db);

  static const _key = 'windowsWindowPlacement';
  final AppDatabase _db;

  Future<WindowsWindowPlacement?> load() async {
    final row =
        await (_db.select(_db.preferences)..where(
              (p) =>
                  p.scope.equals('global') &
                  p.scopeId.equals('global') &
                  p.key.equals(_key),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    try {
      return WindowsWindowPlacement.fromMap(jsonDecode(row.valueJson));
    } on FormatException {
      return null;
    }
  }

  Future<void> save(WindowsWindowPlacement placement) async {
    await _db
        .into(_db.preferences)
        .insertOnConflictUpdate(
          PreferencesCompanion.insert(
            scope: 'global',
            scopeId: 'global',
            key: _key,
            valueJson: jsonEncode(placement.toMap()),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }
}
