import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/models/locator.dart';
import '../../domain/services/book_progress.dart';
import '../../domain/services/publication_file.dart';
import '../../engine/normalization/text_anchor.dart';
import '../database/app_database.dart';
import '../repositories/drift_book_repository.dart';
import 'cloud_read_cache.dart';
import 'online_book.dart';
import 'webdav.dart';

/// 索引交接后才补书架，文件临时不可用时不能用估计值覆盖上次确认的资料。
class OnlineReadingRecords {
  OnlineReadingRecords(this.book, this.db);
  final OnlineBook book;
  final AppDatabase db;
  StreamSubscription<void>? _watch;
  void attach() {
    book.onIndexed = _ready;
    book.stopRecords = () async {
      await _watch?.cancel();
    };
  }

  void _ready() {
    final catalog = book.content.current.value!;
    DriftBookRepository(db)
        .completeLinkedBook(
          book.id,
          book.sourceHash,
          catalog,
          title: book.publicationTitle,
          author: book.publicationAuthor,
        )
        .ignore();
    final disk = book.readCache;
    if (disk == null || !CloudReadCache.reusable(book.entry)) return;
    final rows = db.select(db.annotations)
      ..where(
        (t) => t.bookId.equals(book.id) & t.kind.isIn(['note', 'highlight']),
      );
    _watch = rows
        .watch()
        .asyncMap(
          (notes) => withReadPriority(
            ReadPriority.indexing,
            () => _savePositions(disk, notes),
          ),
        )
        .listen(
          null,
          onError: (Object _) {
            // 书库销毁或切换账号不能影响正在退出的阅读页。
          },
        );
  }

  // 只整理有批注的章节，复用阅读器已解析的正文。每一条用原始定位的摘要核对，
  // 不复制摘录、想法或正文。导出不持有网络连接，不会在事务内请求文件。
  Map<String, double>? _known;
  Future<void> _savePositions(
    CloudReadCache disk,
    List<AnnotationRow> notes,
  ) async {
    if (!book.verified || notes.isEmpty) return;
    final previous = _known ??= await verifiedNotePositions(
      disk.root,
      book.id,
      book.sourceHash,
      version: book.entry.version,
    );
    final verified = <String, double>{};
    final catalog = book.content.current.value!;
    final chapters = catalog.chapters;
    final map = {for (final c in chapters) c.id: c};
    for (final n in notes) {
      if (!book.verified) return;
      final key = cloudKey(n.startLocatorJson);
      if (previous[key] case final p?) {
        verified[key] = p;
        continue;
      }
      try {
        final old = Locator.fromJson(jsonDecode(n.startLocatorJson));
        if (old.bookId != book.id ||
            old.needsRelocation ||
            old.contentVersion != 1) {
          continue;
        }
        final at = await book.content.resolve(old);
        if (at == null) continue;
        final chapter = map[at.chapterId];
        if (chapter == null || chapter.estimatedLength) continue;
        final content = await book.displayChapter(chapter, textOnly: true);
        if (!content.blocks.any((b) => b.id == at.blockId)) continue;
        final fraction = fractionOfLocator(
          content: content,
          bookId: book.id,
          contentVersion: at.contentVersion,
          chapterId: chapter.id,
          locator: at,
        );
        verified[key] = bookProgressAt(
          chapters,
          catalog.textLength,
          chapter.ordinal,
          fraction,
        );
      } catch (_) {
        // 旧位置辨认不出或断网时只保留摘录，下一次打开可以重新核对。
      }
    }
    if (!book.verified || verified.isEmpty) return;
    _known = verified;
    disk.put(
      _key(book.sourceHash),
      -6,
      utf8.encode(jsonEncode([disk.source, book.entry.version, verified])),
    );
  }
}

String _key(String source) => cloudKey('note-positions-1:$source');

/// 只有已验证的同一版来源才可复用。文件清理、换版和取消授权不会触发整库联网。
Future<Map<String, double>> verifiedNotePositions(
  String? cache,
  String book,
  String hash, {
  String? version,
}) async {
  if (cache == null || !hash.startsWith('cloud:')) return const {};
  final disk = CloudReadCache(cache, book, '');
  final bytes = await disk.read(_key(hash), -6);
  if (bytes == null) return const {};
  try {
    final data = jsonDecode(utf8.decode(bytes));
    if (data case [String source, String saved, Map<String, dynamic> values]) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(source)) return const {};
      final snapshot = await disk.read(source, -1);
      if (snapshot == null ||
          utf8.decode(snapshot) != saved ||
          version != null && saved != version) {
        return const {};
      }
      return Map<String, double>.from(values);
    }
  } catch (_) {
    // 不完整的派生缓存不能作为百分比证据。
  }
  return const {};
}

String? verifiedProgressText(Map<String, double> positions, String raw) {
  final value = positions[cloudKey(raw)];
  return value == null || !value.isFinite || value < 0 || value > 1
      ? null
      : '${(value * 100).toStringAsFixed(2)}%';
}
