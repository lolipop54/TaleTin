/// [ReadingPositionRepository] 的 drift 实现（设计文档 7.1）。
///
/// 位置按 JSON 存整行覆盖；解码失败（旧格式或坏数据）当作没读过，
/// 让上层回到「从第一段正文开始」，而不是卡在错误上。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/models/locator.dart';
import '../../domain/repositories/reading_position_repository.dart';
import '../database/app_database.dart';

class DriftReadingPositionRepository implements ReadingPositionRepository {
  DriftReadingPositionRepository(this._db);

  final AppDatabase _db;

  @override
  Future<ReadingPosition?> load(String bookId) async {
    final row = await (_db.select(
      _db.readingPositions,
    )..where((t) => t.bookId.equals(bookId))).getSingleOrNull();
    if (row == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(row.locatorJson);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    final Locator locator;
    try {
      locator = Locator.fromJson(decoded);
    } on TypeError {
      // JSON 能解析，字段类型却不对时也按损坏的进度处理。
      return null;
    }
    if (locator.chapterId.isEmpty) return null;
    if (locator.blockId.isEmpty && !_isChapterStart(decoded, locator, bookId)) {
      return null;
    }
    return ReadingPosition(
      locator: locator,
      progressBasis: decoded['progressBasis'] == 'content'
          ? ReadingProgressBasis.content
          : ReadingProgressBasis.legacyVisual,
      source: decoded['source'] == 'listening'
          ? ReadingPositionSource.listening
          : ReadingPositionSource.visual,
      progress: (row.progress ?? 0).clamp(0.0, 1.0),
    );
  }

  // 没有正文块的整页图用空块号和零偏移表示章首。缺字段时 fromJson
  // 也会补出相同的默认值，必须核对实际写入的字段，不能把残缺的选段当成章首。
  bool _isChapterStart(
    Map<String, Object?> raw,
    Locator point,
    String bookId,
  ) =>
      raw['blockId'] == '' &&
      raw['utf16Offset'] == 0 &&
      raw['contentVersion'] is int &&
      point.bookId == bookId &&
      (raw['source'] == null || raw['source'] == 'visual') &&
      !point.needsRelocation &&
      point.exact.isEmpty &&
      point.prefix.isEmpty &&
      point.suffix.isEmpty &&
      point.imageResource == null &&
      point.imageY == null &&
      point.imageSide == null &&
      point.pdfY == null;

  @override
  Future<void> save(ReadingPosition position) async {
    await _db
        .into(_db.readingPositions)
        .insertOnConflictUpdate(
          ReadingPositionsCompanion.insert(
            bookId: position.locator.bookId,
            locatorJson: jsonEncode({
              ...position.locator.toJson(),
              'source': position.source.name,
              'progressBasis': position.progressBasis.name,
            }),
            progress: Value(position.progress.clamp(0.0, 1.0)),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }
}
