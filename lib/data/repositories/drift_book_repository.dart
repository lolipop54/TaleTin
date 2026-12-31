/// [BookRepository] 的 drift 实现。
///
/// 一份导入在同一事务里写书籍与章节：事务提交即书架可见
/// （设计文档 6.1），避免出现只有书名没有正文的半本书。
library;

import 'dart:convert';
import 'folder_import_group.dart';

import '../../domain/services/content_session.dart';

import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/book.dart';
import '../../domain/models/book_cover_choice.dart';
import '../../domain/models/book_document.dart';
import '../../domain/repositories/book_repository.dart';
import '../../engine/parsers/epub/epub_parser.dart';
import '../database/app_database.dart';
import 'book_cover_repository.dart';
import '../mappers/book_mapper.dart';
import '../services/book_source_path.dart';
import '../services/book_source_availability.dart';
import '../services/book_source_integrity.dart';
import '../services/source_position_preparation.dart';
import 'drift_reading_statistics_repository.dart';

const _sourceFileName = 'sourceFileName';
const _shelfPin = 'shelfPinRank';
const _editedBookInfo = 'editedBookInfo';

// 独立函数限定闭包捕获范围，避免同方法的数据库事务闭包让 this 随任务发送。
Future<Map<String, String>> _resolveLegacyTitlesInBackground(
  String source,
  List<Chapter> candidates,
) => Isolate.run(() => EpubParser.resolveLegacyTitles(source, candidates));

class DriftBookRepository implements BookRepository {
  DriftBookRepository(this._db, {this.libraryRoot, this.catalog});

  final AppDatabase _db;
  final String? libraryRoot;
  // 活动内容优先于持久清单。只读回调，不由界面维护第二份章表。
  final ContentCatalog? Function(String id)? catalog;
  late final _sourceIntegrity = BookSourceIntegrity(libraryRoot);
  final _checkedTitles = <String>{};

  @override
  Future<Set<String>> existingIds(Iterable<String> ids) async {
    final selected = ids.toSet().toList();
    final found = <String>{};
    // Stay below the parameter limit even for a large multi-selection.
    for (var start = 0; start < selected.length; start += 512) {
      final query = _db.selectOnly(_db.books)
        ..addColumns([_db.books.id])
        ..where(_db.books.id.isIn(selected.skip(start).take(512)));
      found.addAll((await query.get()).map((r) => r.read(_db.books.id)!));
    }
    return found;
  }

  @override
  Future<void> setShelfPins(
    List<String> orderedIds, {
    required bool pinned,
  }) => _db.transaction(() async {
    final ids = orderedIds.toSet().toList();
    final preferences = _db.preferences;
    if (!pinned) {
      for (var start = 0; start < ids.length; start += 512) {
        await (_db.delete(preferences)..where(
              (t) =>
                  t.scope.equals('book') &
                  t.key.equals(_shelfPin) &
                  t.scopeId.isIn(ids.skip(start).take(512)),
            ))
            .go();
      }
      return;
    }

    final activeIds = <String>{};
    final books = _db.books;
    for (var start = 0; start < ids.length; start += 512) {
      final query = _db.selectOnly(books)
        ..addColumns([books.id])
        ..where(
          books.id.isIn(ids.skip(start).take(512)) &
              books.status.isNotValue(BookStatus.removed.code),
        );
      activeIds.addAll((await query.get()).map((row) => row.read(books.id)!));
    }
    if (activeIds.isEmpty) return;
    final max = await _db
        .customSelect(
          "SELECT COALESCE(MAX(CAST(value_json AS INTEGER)), 0) AS pin_rank "
          "FROM preferences WHERE scope = 'book' AND key = ?",
          variables: [Variable.withString(_shelfPin)],
        )
        .getSingle();
    final now = DateTime.now().toUtc();
    var rank = max.read<int>('pin_rank') + activeIds.length;
    // 越靠前的书分到越大的数字。忽略已置顶的行，混选或重复提交都不会移动它们。
    await _db.batch((batch) {
      batch.insertAll(preferences, [
        for (final id in ids)
          if (activeIds.contains(id))
            PreferencesCompanion.insert(
              scope: 'book',
              scopeId: id,
              key: _shelfPin,
              valueJson: jsonEncode(rank--),
              updatedAt: now,
            ),
      ], mode: InsertMode.insertOrIgnore);
    });
  });

  @override
  Future<void> updateDisplayInfo(
    String id, {
    required String title,
    required String author,
  }) => _db.transaction(() async {
    if (title.isEmpty) throw ArgumentError.value(title, 'title');
    final book = _db.select(_db.books)
      ..where(
        (t) => t.id.equals(id) & t.status.isNotValue(BookStatus.removed.code),
      );
    final row = await book.getSingleOrNull();
    if (row == null) throw StateError('这本书已不在书架中');
    if (row.title == title && row.author == author) return;
    final edited = await _loadEditedInfo(id);
    // 保存原显示书名供旧书按文件名排序；重新解析时只保留用户确实改过的字段。
    if (row.title != title) {
      edited.putIfAbsent('originalTitle', () => row.title);
    }
    if (row.author != author) edited['authorEdited'] = true;
    await (_db.update(_db.books)..where((t) => t.id.equals(id))).write(
      BooksCompanion(title: Value(title), author: Value(author)),
    );
    await _db
        .into(_db.preferences)
        .insertOnConflictUpdate(
          PreferencesCompanion.insert(
            scope: 'book',
            scopeId: id,
            key: _editedBookInfo,
            valueJson: jsonEncode(edited),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  });

  Future<Map<String, dynamic>> _loadEditedInfo(String id) async {
    final row =
        await (_db.select(_db.preferences)..where(
              (t) =>
                  t.scope.equals('book') &
                  t.scopeId.equals(id) &
                  t.key.equals(_editedBookInfo),
            ))
            .getSingleOrNull();
    return row == null
        ? <String, dynamic>{}
        : jsonDecode(row.valueJson) as Map<String, dynamic>;
  }

  /// 仅补齐原链接的资料。编辑标记和用户当前输入必须在同一事务中读取。
  Future<void> completeLinkedBook(
    String id,
    String hash,
    ContentCatalog catalog, {
    required String title,
    required String author,
  }) => _db.transaction(() async {
    if (!hash.startsWith('cloud:')) return;
    Expression<bool> same($BooksTable b) =>
        b.id.equals(id) &
        b.sourceHash.equals(hash) &
        b.status.equals(BookStatus.active.code);
    final row = await (_db.select(_db.books)..where(same)).getSingleOrNull();
    if (row == null) return;
    final edited = await _loadEditedInfo(id);
    final name = title.isNotEmpty && !edited.containsKey('originalTitle')
        ? title
        : row.title;
    final writer =
        author.isNotEmpty &&
            edited['authorEdited'] != true &&
            row.author.isEmpty
        ? author
        : row.author;
    if (row.author == writer &&
        row.title == name &&
        row.textLength == catalog.textLength &&
        row.chapterCount == catalog.chapters.length) {
      return;
    }
    await (_db.update(_db.books)..where(same)).write(
      BooksCompanion(
        title: Value(name),
        author: Value(writer),
        textLength: Value(catalog.textLength),
        chapterCount: Value(catalog.chapters.length),
      ),
    );
  });

  /// 书架观察流：旧版已删除记录不出现（设计文档 7.3），并带上阅读进度。
  ///
  /// 进度来自 `reading_positions`，所以那张表变化时也要重新发一次，
  /// 否则读完退回书架看到的还是旧百分比。
  @override
  Stream<List<Book>> watchActiveBooks() {
    final books = Stream<List<Book>>.multi((out) {
      Future<void> pending = Future.value();
      void refresh() {
        pending = pending
            .then((_) async => out.add(await _loadActiveBooks()))
            .catchError(
              (Object error, StackTrace stack) => out.addError(error, stack),
            );
      }

      // 完成记录是已读状态的事实来源，撤销已读同样刷新书架。
      final changes = _db
          .tableUpdates(
            TableUpdateQuery.allOf([
              for (final name in [
                'books',
                'reading_positions',
                'preferences',
                'book_completions',
              ])
                TableUpdateQuery.onTableName(name),
            ]),
          )
          .listen((_) => refresh());
      refresh();
      out.onCancel = changes.cancel;
    });
    return watchBookSources(books, checkSource: _sourceIntegrity.check);
  }

  Future<List<Book>> _loadActiveBooks() async {
    final query = _db.select(_db.books)
      ..where((t) => t.status.isNotValue(BookStatus.removed.code))
      ..orderBy([
        (t) => OrderingTerm.desc(t.importedAt),
        (t) => OrderingTerm.asc(t.title),
      ]);
    return _withReadingProgress(await query.get());
  }

  /// 补上阅读进度（设计文档 6.3）：直接使用阅读位置里存的全书进度。
  /// 对外发布版本均已保存精确比例，0 也是有效值，不再按章节估算。
  /// 没读过（没有 reading_positions 行）时保持 null = 未读。
  Future<List<Book>> _withReadingProgress(List<BookRow> rows) async {
    if (rows.isEmpty) return const [];
    final bookIds = [for (final row in rows) row.id];
    final covers = await DriftBookCoverRepository.load(_db, bookIds);
    final defaults = await DriftBookCoverRepository.loadDefaults(_db);
    final positionTable = _db.readingPositions;
    // 翻页会刷新后台书架；只取比例和时间，不读取章节或传回位置 JSON。
    final positions =
        await (_db.selectOnly(positionTable)
              ..addColumns([
                positionTable.bookId,
                positionTable.progress,
                positionTable.updatedAt,
              ])
              ..where(positionTable.bookId.isIn(bookIds)))
            .get();
    final positionOf = {
      for (final row in positions)
        row.read(positionTable.bookId)!: (
          progress: ((row.read(positionTable.progress) ?? 0) * 100).clamp(
            0.0,
            100.0,
          ),
          updatedAt: row.read(positionTable.updatedAt)!,
        ),
    };
    final shelfPreferences =
        await (_db.select(_db.preferences)..where(
              (t) =>
                  t.scope.equals('book') &
                  t.key.isIn([_sourceFileName, _shelfPin, _editedBookInfo]) &
                  t.scopeId.isIn(bookIds),
            ))
            .get();
    final properties = {
      for (final row in shelfPreferences)
        (row.scopeId, row.key): jsonDecode(row.valueJson),
    };
    final completed = await _db
        .customSelect(
          'SELECT DISTINCT book_id FROM book_completions WHERE revoked_at IS NULL',
        )
        .get();
    final finishedIds = {
      for (final row in completed) row.read<String>('book_id'),
    };
    return [
      for (final row in rows)
        bookFromRow(row).copyWith(
          finished: finishedIds.contains(row.id),
          lastReadAt: positionOf[row.id]?.updatedAt,
          readProgress: positionOf[row.id]?.progress,
          sourceFileName: properties[(row.id, _sourceFileName)] as String?,
          originalTitle:
              (properties[(row.id, _editedBookInfo)] as Map?)?['originalTitle']
                  as String?,
          shelfPinRank: properties[(row.id, _shelfPin)] as int?,
          coverChoice: BookCoverChoice.resolve(
            covers[row.id],
            defaults[BookFormat.fromCode(row.format)],
          ),
        ),
    ];
  }

  @override
  Future<Book?> findById(String id) async {
    final row = await (_db.select(
      _db.books,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    final covers = await DriftBookCoverRepository.load(_db, [id]);
    final defaults = await DriftBookCoverRepository.loadDefaults(_db);
    final current = catalog?.call(id);
    return _sourceIntegrity.check(
      bookFromRow(row).copyWith(
        chapterCount: current?.chapters.length,
        textLength: current?.textLength,
        coverChoice: BookCoverChoice.resolve(
          covers[id],
          defaults[BookFormat.fromCode(row.format)],
        ),
      ),
    );
  }

  @override
  Future<List<Chapter>> chaptersOf(String bookId) async {
    final current = catalog?.call(bookId);
    if (current != null) return current.chapters;
    final rows =
        await (_db.select(_db.chapters)
              ..where((t) => t.bookId.equals(bookId))
              ..orderBy([(t) => OrderingTerm.asc(t.ordinal)]))
            .get();
    final chapters = [for (final row in rows) chapterFromRow(row)];
    final root = libraryRoot;
    if (root == null || _checkedTitles.contains(bookId)) return chapters;
    final candidates = chapters
        .where((c) => c.title == '第 ${c.ordinal + 1} 章')
        .toList();
    if (candidates.isEmpty) return chapters;
    final book = await findById(bookId);
    final source = bookSourcePath(p.join(root, bookId), 'epub');
    if (book?.format != BookFormat.epub || !await File(source).exists()) {
      return chapters;
    }
    // 回查在后台完成，只改标题，不重建正文或改变阅读位置的章节 ID。
    final titles = await _resolveLegacyTitlesInBackground(source, candidates);
    await _db.transaction(() async {
      for (final chapter in candidates) {
        final title = titles[chapter.id]!;
        if (title == chapter.title) continue;
        await (_db.update(_db.chapters)
              ..where((t) => t.bookId.equals(bookId) & t.id.equals(chapter.id)))
            .write(ChaptersCompanion(title: Value(title)));
      }
    });
    _checkedTitles.add(bookId);
    return [
      for (final chapter in chapters)
        Chapter(
          id: chapter.id,
          ordinal: chapter.ordinal,
          title: titles[chapter.id] ?? chapter.title,
          contentPath: chapter.contentPath,
          textLength: chapter.textLength,
          href: chapter.href,
        ),
    ];
  }

  @override
  Future<Book?> findByHash(String sourceHash) async {
    final row = await (_db.select(
      _db.books,
    )..where((t) => t.sourceHash.equals(sourceHash))).getSingleOrNull();
    return row == null ? null : bookFromRow(row);
  }

  /// 新增导入：书籍 + 章节一次事务写入。
  @override
  Future<void> commitImport(ImportCommit commit) => _db.transaction(() async {
    await _db.into(_db.books).insert(bookToCompanion(commit.book));
    await assignFolderGroup(_db, commit);
    if (commit.book.sourceFileName != null) {
      await _db
          .into(_db.preferences)
          .insertOnConflictUpdate(
            PreferencesCompanion.insert(
              scope: 'book',
              scopeId: commit.book.id,
              key: _sourceFileName,
              valueJson: jsonEncode(commit.book.sourceFileName),
              updatedAt: DateTime.now().toUtc(),
            ),
          );
    }
    await _insertChapters(commit);
    await _savePositionProof(commit);
  });

  /// 复用已删除书籍的 bookId 重新激活：覆盖元数据并替换全部章节。
  @override
  Future<void> reactivateImport(
    ImportCommit commit,
  ) => _db.transaction(() async {
    final id = commit.book.id;
    final edited = await _loadEditedInfo(id);
    var updated = bookToCompanion(commit.book);
    if (commit.folderGroup != null) {
      // 解析期间用户可能已经在书架手动移动这本书，保留提交时的归属。
      updated = updated.copyWith(groupId: const Value.absent());
    }
    // 在同一事务中取当前显示名：解析期间刚保存的编辑也不能被覆盖。
    if (edited.isNotEmpty) {
      final previous = await (_db.select(
        _db.books,
      )..where((t) => t.id.equals(id))).getSingle();
      updated = updated.copyWith(
        title: edited.containsKey('originalTitle')
            ? Value(previous.title)
            : null,
        author: edited['authorEdited'] == true ? Value(previous.author) : null,
      );
    }
    await (_db.update(_db.books)..where((t) => t.id.equals(id))).write(updated);
    await assignFolderGroup(_db, commit);
    await (_db.delete(
      _db.chapters,
    )..where((t) => t.bookId.equals(commit.book.id))).go();
    if (commit.book.sourceFileName != null) {
      await _db
          .into(_db.preferences)
          .insertOnConflictUpdate(
            PreferencesCompanion.insert(
              scope: 'book',
              scopeId: commit.book.id,
              key: _sourceFileName,
              valueJson: jsonEncode(commit.book.sourceFileName),
              updatedAt: DateTime.now().toUtc(),
            ),
          );
    }
    await _insertChapters(commit);
    if (commit.sourceChanged) {
      await _markLocationsForRelocation(commit.book.id);
    }
    await _savePositionProof(commit);
  });

  Future<void> _savePositionProof(ImportCommit commit) async {
    final proof = commit.positionProof;
    if (proof == null) return;
    await _db
        .into(_db.preferences)
        .insertOnConflictUpdate(
          PreferencesCompanion.insert(
            scope: 'book',
            scopeId: commit.book.id,
            key: sourcePositionProofKey,
            valueJson: jsonEncode(proof.toJson()),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }

  /// 与新章节同一事务发布，防止中途退出后旧位置被当作新正文位置。
  Future<void> _markLocationsForRelocation(String bookId) async {
    String mark(String raw) {
      final value = jsonDecode(raw) as Map<String, dynamic>;
      value['needsRelocation'] = true;
      return jsonEncode(value);
    }

    final positions = await (_db.select(
      _db.readingPositions,
    )..where((t) => t.bookId.equals(bookId))).get();
    for (final row in positions) {
      // 新正文找不到原句时允许从起点阅读，但保留更新前最后确认的位置证据。
      if ((jsonDecode(row.locatorJson) as Map)['needsRelocation'] != true) {
        await _db
            .into(_db.preferences)
            .insertOnConflictUpdate(
              PreferencesCompanion.insert(
                scope: 'book',
                scopeId: bookId,
                key: 'sourcePreviousPosition',
                valueJson: jsonEncode({
                  'locator': jsonDecode(row.locatorJson),
                  'progress': row.progress,
                }),
                updatedAt: DateTime.now().toUtc(),
              ),
            );
      }
      await (_db.update(
        _db.readingPositions,
      )..where((t) => t.bookId.equals(bookId))).write(
        ReadingPositionsCompanion(locatorJson: Value(mark(row.locatorJson))),
      );
    }
    final notes = await (_db.select(
      _db.annotations,
    )..where((t) => t.bookId.equals(bookId))).get();
    for (final row in notes) {
      await (_db.update(
        _db.annotations,
      )..where((t) => t.id.equals(row.id))).write(
        AnnotationsCompanion(
          startLocatorJson: Value(mark(row.startLocatorJson)),
          endLocatorJson: row.endLocatorJson == null
              ? const Value.absent()
              : Value(mark(row.endLocatorJson!)),
        ),
      );
    }
    final drafts =
        await (_db.select(_db.preferences)..where(
              (t) =>
                  t.scope.equals('book') &
                  t.scopeId.equals(bookId) &
                  t.key.equals('noteDraft'),
            ))
            .get();
    for (final row in drafts) {
      final draft = jsonDecode(row.valueJson) as Map<String, dynamic>;
      for (final key in ['start', 'end']) {
        (draft[key] as Map<String, dynamic>)['needsRelocation'] = true;
      }
      await (_db.update(_db.preferences)..where(
            (t) =>
                t.scope.equals('book') &
                t.scopeId.equals(bookId) &
                t.key.equals('noteDraft'),
          ))
          .write(PreferencesCompanion(valueJson: Value(jsonEncode(draft))));
    }
  }

  @override
  Future<void> markContentMissing(Iterable<String> bookIds) async {
    final ids = bookIds.toList();
    if (ids.isEmpty) return;
    await (_db.update(_db.books)..where((t) => t.id.isIn(ids))).write(
      const BooksCompanion(status: Value('contentMissing')),
    );
  }

  /// 同一事务清除书籍和关联数据；临时清理任务只供文件删除中断后恢复。
  @override
  Future<void> markRemoved(String bookId, DateTime deletedAt) =>
      _db.transaction(() => _writeRemoved(bookId, deletedAt));

  Future<void> _writeRemoved(String bookId, DateTime deletedAt) async {
    await (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
      BooksCompanion(
        status: Value(BookStatus.removed.code),
        deletedAt: Value(deletedAt),
      ),
    );
    await (_db.delete(
      _db.chapters,
    )..where((t) => t.bookId.equals(bookId))).go();
    await (_db.delete(
      _db.readingPositions,
    )..where((t) => t.bookId.equals(bookId))).go();
    await (_db.delete(
      _db.annotations,
    )..where((t) => t.bookId.equals(bookId))).go();
    await (_db.delete(
      _db.preferences,
    )..where((t) => t.scopeId.equals(bookId))).go();
    await (_db.delete(
      _db.importJobs,
    )..where((t) => t.targetBookId.equals(bookId))).go();
    await DriftReadingStatisticsRepository(_db).deleteBook(bookId);
    await _db.customStatement('DELETE FROM book_completions WHERE book_id=?', [
      bookId,
    ]);
    _db.notifyUpdates({const TableUpdate('book_completions')});
    // 数据和文件无法同一事务提交。只暂存清理任务ID，不保留旧书名、来源或阅读数据；
    // 文件删除成功即删除此任务，失败由现有启动恢复继续处理。
    await upsertJob(
      ImportJobRecord(
        id: 'delete:$bookId',
        stage: 'deleting',
        targetBookId: bookId,
      ),
    );
    await (_db.delete(_db.books)..where((t) => t.id.equals(bookId))).go();
    _checkedTitles.remove(bookId);
    await _sourceIntegrity.forget(bookId);
  }

  @override
  Future<Set<String>> markRemovedMany(
    Iterable<String> ids,
    DateTime deletedAt,
  ) => _db.transaction(() async {
    final failed = <String>{};
    for (final id in ids) {
      // Keep writes in the outer Drift notification scope. An explicit SQLite
      // savepoint preserves per-book rollback without child stream notifications.
      await _db.customStatement('SAVEPOINT gt_delete_book');
      try {
        await _writeRemoved(id, deletedAt);
        await _db.customStatement('RELEASE SAVEPOINT gt_delete_book');
      } catch (_) {
        await _db.customStatement('ROLLBACK TO SAVEPOINT gt_delete_book');
        await _db.customStatement('RELEASE SAVEPOINT gt_delete_book');
        failed.add(id);
      }
    }
    return failed;
  });

  @override
  Future<List<Book>> deletedBooks() async {
    final rows = await (_db.select(
      _db.books,
    )..where((t) => t.status.equals(BookStatus.removed.code))).get();
    return [for (final row in rows) bookFromRow(row)];
  }

  @override
  Future<int> purgeOrphanChapters() {
    return _db.customUpdate(
      'DELETE FROM chapters WHERE book_id IN '
      "(SELECT id FROM books WHERE status = ?)",
      variables: [Variable.withString(BookStatus.removed.code)],
      updates: {_db.chapters},
    );
  }

  @override
  Future<void> upsertJob(ImportJobRecord job) => _db
      .into(_db.importJobs)
      .insertOnConflictUpdate(
        ImportJobsCompanion.insert(
          id: job.id,
          stage: job.stage,
          stagingPath: Value(job.stagingPath),
          targetBookId: Value(job.targetBookId),
          updatedAt: DateTime.now().toUtc(),
        ),
      );

  @override
  Future<void> deleteJob(String jobId) =>
      (_db.delete(_db.importJobs)..where((t) => t.id.equals(jobId))).go();

  @override
  Future<List<ImportJobRecord>> pendingJobs() async {
    final rows = await _db.select(_db.importJobs).get();
    return [
      for (final row in rows)
        ImportJobRecord(
          id: row.id,
          stage: row.stage,
          stagingPath: row.stagingPath,
          targetBookId: row.targetBookId,
        ),
    ];
  }

  Future<void> _insertChapters(ImportCommit commit) async {
    if (commit.chapters.isEmpty) return;
    await _db.batch((batch) {
      batch.insertAll(_db.chapters, [
        for (final c in commit.chapters) chapterToCompanion(commit.book.id, c),
      ]);
    });
  }
}
