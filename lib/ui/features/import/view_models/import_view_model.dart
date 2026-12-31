import 'package:taletin/core/diagnostics/app_errors.dart';

import 'dart:typed_data';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../app/di/app_providers.dart';
import '../../../../core/errors/import_error.dart';
import '../../../../core/diagnostics/reader_work_trace.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/models/import_job.dart';
import '../../../../domain/services/book_parser.dart';
import '../../../../domain/services/document_platform.dart';
import '../../../../domain/use_cases/import_books.dart';

part 'import_state.dart';

class ImportViewModel extends Notifier<ImportState> {
  final _selections = <_ImportBatch>[];

  void _publishBatches({List<ImportItem>? items}) {
    state = state.copyWith(
      items: items,
      batches: [for (final batch in _selections) batch.progress],
      running:
          _selections.isNotEmpty || _running.isNotEmpty || _batches.isNotEmpty,
    );
  }

  void cancelFolders() {
    final folder = state.folderProgress;
    if (folder != null) cancelBatch(folder.id);
  }

  void cancelBatch(Object id) {
    final batch = _selections.where((b) => b.id == id).firstOrNull;
    if (batch == null || batch.stopping) return;
    batch.stopping = true;
    // 一次移除本批还没完成的占位，避免逐本重建书架。提交中的书安全收尾。
    final keep = <ImportItem>[];
    final pending = <String>[];
    for (final item in state.items) {
      if (!batch.keys.contains(item.key) ||
          item.stage.isFinished ||
          item.stage == ImportStage.committing) {
        keep.add(item);
        continue;
      }
      batch.cancel.cancel(item.key);
      if (item.bookId case final String bookId) pending.add(bookId);
    }
    if (pending.isNotEmpty) {
      batch.cleanup = _removeUnprepared(pending)
          .catchError((Object error, StackTrace stack) {
            AppErrors.report(error, stack, operation: '清理已取消的导入占位失败');
          });
    }
    _publishBatches(items: keep);
  }

  Future<void> enqueueFolders(
    List<PickedDocument> books,
    Map<String, String> groups,
  ) async {
    if (state.folderProgress != null || books.isEmpty) return;
    if (_running.isEmpty && _batches.isEmpty) _cancel.reset();
    final task = Completer<void>();
    _batches.add(task);
    final selection = _ImportBatch(books.length, folder: true);
    _selections.add(selection);
    _publishBatches();
    try {
      // 只登记当前批。整次选择保留轻量路径，避免上千份封面和进度条目常驻。
      for (var offset = 0; offset < books.length; offset += 32) {
        if (selection.stopping) break;
        final batch = <PickedDocument>[];
        for (final book in books.skip(offset).take(32)) {
          final name = groups[p.dirname(Uri.parse(book.uri).toFilePath())];
          batch.add(
            name == null
                ? book
                : PickedDocument(
                    uri: book.uri,
                    name: book.name,
                    sizeBytes: book.sizeBytes,
                    folderGroup: name,
                  ),
          );
        }
        await _enqueue(batch, folder: selection, offset: offset);
        final visible =
            ref.read(libraryBooksProvider).value?.map((b) => b.id).toSet() ??
            <String>{};
        state = state.copyWith(
          running: true,
          items: [
            for (final item in state.items)
              if (!selection.keys.contains(item.key) ||
                  !visible.contains(item.bookId) ||
                  (item.stage != ImportStage.done &&
                      item.stage != ImportStage.duplicate))
                item,
          ],
        );
        selection.keys.clear();
      }
    } finally {
      _selections.remove(selection);
      _batches.remove(task);
      task.complete();
      _publishBatches();
    }
  }

  final _reparseKeys = <String>{};

  /// 封面上的重新导入复用旧 bookId；失败重试仍走重解析，不能退回路径查重。
  void reimport(PickedDocument document, {required String bookId}) {
    if (_running.contains(document.uri)) return;
    if (_running.isEmpty && _batches.isEmpty) _cancel.reset();
    _reparseKeys.add(document.uri);
    state = state.copyWith(
      items: _merge(state.items, [
        ImportItem(document: document, bookId: bookId),
      ]),
    );
    _run({document.uri});
  }

  /// 先发布待导入条目，再后台读取；TXT 编码和章节规则使用流水线自动识别。
  Future<void> enqueue(List<PickedDocument> documents) => _enqueue(documents);

  Future<void> _enqueue(
    List<PickedDocument> documents, {
    _ImportBatch? folder,
    int offset = 0,
  }) async {
    if (_running.isEmpty && _batches.isEmpty) _cancel.reset();
    final existingIds =
        ref.read(libraryBooksProvider).value?.map((b) => b.id).toSet() ??
        <String>{};
    // 登记来源期间还未进入 _running，也不能让第二次拖入抢走同一路径。
    final claimed = {
      for (final item in state.items)
        if (!item.stage.isFinished || existingIds.contains(item.bookId))
          item.key,
    };
    final added = [
      for (final document in documents)
        if (!_running.contains(document.uri) && claimed.add(document.uri))
          ImportItem(document: document),
    ];
    if (added.isEmpty) return;
    final items = _merge(state.items, added);
    final batch =
        folder ?? (documents.length > 1 ? _ImportBatch(added.length) : null);
    if (batch == null) {
      state = state.copyWith(items: items);
    } else {
      if (folder == null) _selections.add(batch);
      batch.keys.addAll(added.map((item) => item.key));
      _publishBatches(items: items);
    }
    try {
      await _registerAndRun(added, selection: batch, offset: offset);
    } finally {
      if (batch != null && folder == null) {
        _selections.remove(batch);
        _publishBatches();
      }
    }
  }

  /// 外部打开先按来源查重，复用原书及阅读数据，不重新导入。
  Future<String?> findExternalBook(PickedDocument document) async {
    final uri = Uri.parse(document.uri);
    // Android 与 Dart 对文件名标点的 URI 编码可能不同，按导入时的规范统一。
    final identity = uri.scheme == 'file'
        ? Uri.file(p.normalize(uri.toFilePath())).toString()
        : document.uri;
    final book = await ref.read(bookRepositoryProvider).findByHash(identity);
    return book == null || book.status == BookStatus.removed ? null : book.id;
  }

  /// 调用方已展示书架。成功才返回可打开的书籍，失败和取消沿用队列提示。
  Future<String?> importExternal(PickedDocument document) async {
    final alreadyRunning = _find(document.uri);
    if (alreadyRunning != null && !alreadyRunning.stage.isFinished) {
      await waitForIdle();
    } else {
      await enqueue([document]);
    }
    if (!ref.mounted) return null;
    final item = _find(document.uri);
    return item?.stage == ImportStage.done ||
            item?.stage == ImportStage.duplicate
        ? item?.bookId
        : null;
  }

  Future<void> _registerAndRun(
    List<ImportItem> added, {
    _ImportBatch? selection,
    int offset = 0,
  }) async {
    final token = selection?.cancel ?? _cancel;
    final batch = Completer<void>();
    _batches.add(batch);
    state = state.copyWith(running: true);
    try {
      final useCase = ref.read(importBooksProvider);
      for (final item in added) {
        if (selection?.stopping == true) break;
        if (token.isCancelled(item.key)) continue;
        final book = await traceReaderWork(
          'import.register_source',
          () => useCase.registerSource(item.document),
          {'sourceKey': item.key.hashCode, 'bytes': item.document.sizeBytes},
        );
        if (token.isCancelled(item.key)) {
          if (book?.status == BookStatus.preparing) {
            await ref.read(deleteBooksProvider).run([
              book!.id,
            ], now: DateTime.now().toUtc());
          }
          continue;
        }
        final current = _find(item.key);
        if (current != null && book != null) {
          _update(item.key, current.copyWith(bookId: book.id));
        }
      }
      if (selection?.stopping == true) return;
      await _run(
        added.map((item) => item.key).toSet(),
        selection: selection,
        offset: offset,
      );
    } catch (error, appStack) {
      AppErrors.report(error, appStack, operation: '注册导入书籍失败');
      for (final item in added) {
        final current = _find(item.key);
        if (current != null && !current.stage.isFinished) {
          _update(
            item.key,
            current.copyWith(
              stage: ImportStage.failed,
              failure: ImportFailure(ImportErrorCode.unknown, '$error'),
            ),
          );
        }
      }
    } finally {
      // 取消后等已登记的占位清理完再收起按钮，避免马上重选时读到旧记录。
      if (selection?.cleanup case final cleanup?) await cleanup;
      _batches.remove(batch);
      batch.complete();
      state = state.copyWith(
        running:
            _selections.isNotEmpty ||
            _running.isNotEmpty ||
            _batches.isNotEmpty,
      );
    }
  }

  final CancelToken _cancel = CancelToken();

  /// 正在导入的条目，避免重复点击「重试」把同一本导两遍
  final Set<String> _running = <String>{};
  final _batches = <Completer<void>>{};

  /// 交接期间界面已阻止新操作；等整批队列而不是只等当前一本书。
  Future<void> waitForIdle() async {
    while (_batches.isNotEmpty) {
      await Future.wait(_batches.map((batch) => batch.future).toList());
    }
  }

  @override
  ImportState build() => const ImportState();

  /// 选择文件并开始导入。
  ///
  /// 返回需要用户确认编码的条目；界面据此弹出编码预览面板。
  Future<List<ImportItem>> pick({List<PickedDocument>? documents}) async {
    if (state.picking) return const [];
    state = state.copyWith(picking: true);
    List<PickedDocument> picked;
    try {
      picked =
          documents ?? await ref.read(documentPlatformProvider).pickDocuments();
    } finally {
      state = state.copyWith(picking: false);
    }
    if (picked.isEmpty) return const [];

    // 只探测文件头：真实格式与 TXT 编码都在这里定下来
    final items = <ImportItem>[];
    for (final document in picked) {
      // 同一个文件正在导入：不再往队列里排一条（否则这一条永远等不到自己的进度）
      if (_running.contains(document.uri)) continue;
      items.add(await _inspect(document));
    }
    state = state.copyWith(items: _merge(state.items, items));
    return items.where((i) => i.isTxt && !i.charsetConfident).toList();
  }

  /// 新挑的文件并入队列：同一个文件（[ImportItem.key] 相同）替换掉原记录。
  ///
  /// 队列在离开导入页后还留着（导入完成的条目要能改编码重导），所以把同一本书
  /// 删掉再导入时，旧记录还在队列里。直接追加会出现两条同名记录，进度更新
  /// 按 key 找记录，两条会一起动；这里按 key 合并成一条。
  List<ImportItem> _merge(List<ImportItem> existing, List<ImportItem> added) {
    final merged = [...existing];
    for (final item in added) {
      final index = merged.indexWhere((old) => old.key == item.key);
      if (index >= 0) {
        merged[index] = item;
      } else {
        merged.add(item);
      }
    }
    return merged;
  }

  /// 用户在预览面板确认编码与章节规则后启动导入。
  void start(List<ImportItem> inspected, Map<String, TxtImportChoice> choices) {
    if (inspected.isEmpty) return;
    state = state.copyWith(
      items: [
        for (final item in state.items)
          choices.containsKey(item.key)
              ? item.copyWith(txtChoice: choices[item.key])
              : item,
      ],
    );
    _run(inspected.map((i) => i.key).toSet());
  }

  /// 在编码面板里改了编码或章节规则后（重新）导入这一本。
  ///
  /// 已经导入成功的 TXT 会按新规则重新解析并替换正文，复用书籍 ID，
  /// 不产生第二本书。
  void startRetryWithChoice(ImportItem item, TxtImportChoice choice) {
    final reparse =
        item.stage == ImportStage.done || item.stage == ImportStage.duplicate;
    _update(
      item.key,
      item.copyWith(
        txtChoice: choice,
        stage: ImportStage.waiting,
        copiedBytes: 0,
        parseFraction: 0,
        clearFailure: true,
        clearNote: true,
      ),
    );
    _run({item.key}, reparseKeys: reparse ? {item.key} : const {});
  }

  /// 取消某一本：直接从队列移除这条记录，不留「已取消」占位。
  ///
  /// 流水线侧收到取消信号后会停止复制/解析，并清掉暂存目录与任务记录，
  /// 所以库里、缓存里都不会留下这次导入的任何东西。
  void cancel(String key) {
    final batch = _selections.where((b) => b.keys.contains(key)).firstOrNull;
    (batch?.cancel ?? _cancel).cancel(key);
    _remove(key);
  }

  /// 取消整批：尚未结束的条目全部从队列移除。
  void cancelAll() {
    for (final selection in _selections.toList()) {
      cancelBatch(selection.id);
    }
    _cancel.cancelAll();
    bool keep(ImportItem item) =>
        item.stage.isFinished || item.stage == ImportStage.committing;
    final pending = state.items
        .where((i) => !keep(i))
        .map((i) => i.bookId)
        .nonNulls
        .toList();
    if (pending.isNotEmpty) unawaited(_removeUnprepared(pending));
    state = state.copyWith(items: state.items.where(keep).toList());
  }

  /// 重试失败或已取消的条目。
  void retry(String key) {
    final item = _find(key);
    if (item == null || item.isRunning) return;
    _update(
      key,
      item.copyWith(
        stage: ImportStage.waiting,
        copiedBytes: 0,
        parseFraction: 0,
        clearFailure: true,
      ),
    );
    _run({key});
  }

  /// 清空已结束的队列条目。
  void clearFinished() {
    state = state.copyWith(
      items: [
        for (final item in state.items)
          if (!item.stage.isFinished) item,
      ],
    );
  }

  void dismissFinished(String key) {
    if (_find(key)?.stage.isFinished ?? false) _remove(key);
  }

  /// 依次导入指定条目；单本失败不影响其他书。
  Future<void> _run(
    Set<String> keys, {
    Set<String> reparseKeys = const {},
    _ImportBatch? selection,
    int offset = 0,
  }) async {
    final targets = [
      for (final item in state.items)
        if (keys.contains(item.key) &&
            !item.stage.isFinished &&
            !_running.contains(item.key))
          item,
    ];
    if (targets.isEmpty) return;
    final token = selection?.cancel ?? _cancel;
    final batch = Completer<void>();
    _batches.add(batch);
    final remaining = targets.map((i) => i.key).toSet();
    _running.addAll(remaining);
    state = state.copyWith(running: true);
    try {
      final useCase = ref.read(importBooksProvider);
      final choices = {
        for (final item in targets)
          if (item.txtChoice != null) item.key: item.txtChoice!,
      };
      for (final (index, target) in targets.indexed) {
        if (selection?.stopping == true) break;
        if (token.isCancelled(target.key)) continue;
        if (selection != null) {
          selection.current = offset + index + 1;
          if (_selections.first == selection &&
              state.batchProgress?.current != selection.current) {
            _publishBatches();
          }
        }
        final result = await useCase.importOne(
          target.document,
          onProgress: (event) {
            // 多次选择共用解析队列。按实际开始的书切换，避免后来拖入的批次抢按钮。
            if (selection != null &&
                _selections.first != selection &&
                !selection.stopping) {
              _selections.remove(selection);
              _selections.insert(0, selection);
              _publishBatches();
            }
            _onProgress(event);
          },
          cancel: token,
          txtChoice: choices[target.key],
          reparse:
              reparseKeys.contains(target.key) ||
              _reparseKeys.contains(target.key),
          replaceBookId: _reparseKeys.contains(target.key)
              ? target.bookId
              : null,
          onlyIfPresent: target.bookId != null,
        );
        remaining.remove(result.key);
        _running.remove(result.key);
        if (result.stage == ImportStage.done) _reparseKeys.remove(result.key);
        // 取消的条目已经不在队列里，也不需要再更新状态
        if (token.isCancelled(result.key)) continue;
        final current = _find(result.key);
        if (current == null) continue;
        _update(
          result.key,
          current.copyWith(
            stage: result.stage,
            bookId: result.bookId,
            failure: result.failure,
            clearFailure: result.failure == null,
            note: result.note,
          ),
        );
      }
    } finally {
      _running.removeAll(remaining);
      _batches.remove(batch);
      state = state.copyWith(
        running: _running.isNotEmpty || _batches.isNotEmpty,
      );
      batch.complete();
    }
  }

  void _onProgress(ImportProgress progress) {
    final item = _find(progress.key);
    if (item == null) return;
    final stage = switch (progress.stage) {
      ImportStage.copying => ImportStage.copying,
      ImportStage.parsing => ImportStage.parsing,
      ImportStage.committing => ImportStage.committing,
      ImportStage.done => ImportStage.done,
      ImportStage.duplicate => ImportStage.duplicate,
      _ => item.stage,
    };
    _update(
      progress.key,
      item.copyWith(
        stage: stage,
        bookId: progress.bookId,
        coverBytes: progress.coverBytes,
        copiedBytes: progress.copiedBytes,
        parseFraction: progress.fraction,
        note: progress.note,
      ),
    );
  }

  /// 读取文件头，探测真实格式与 TXT 编码。
  Future<ImportItem> _inspect(PickedDocument document) async {
    final platform = ref.read(documentPlatformProvider);
    Uint8List? sample;
    DocumentSession? session;
    try {
      session = await platform.open(document.uri);
      sample = await platform.readChunk(session, 64 * 1024) ?? Uint8List(0);
    } catch (_) {
      // 打不开的条目交给导入流水线给出失败原因
      sample = null;
    } finally {
      if (session != null) {
        try {
          await platform.close(session);
        } catch (_) {
          // 关闭失败不影响后续导入：导入时会重新打开
        }
      }
    }

    if (sample == null) return ImportItem(document: document);

    final format = ref
        .read(parserRegistryProvider)
        .probe(
          FileProbe(
            header: sample,
            sizeBytes: document.sizeBytes ?? 0,
            fileName: document.name,
          ),
        );
    if (format != BookFormat.txt) {
      return ImportItem(document: document, format: format);
    }
    final guess = ref.read(textPreparationProvider).detectEncoding(sample);
    return ImportItem(
      document: document,
      format: format,
      charset: guess.charset,
      charsetConfident: guess.confident,
      sample: sample,
    );
  }

  ImportItem? _find(String key) {
    for (final item in state.items) {
      if (item.key == key) return item;
    }
    return null;
  }

  /// 把某条记录从队列里去掉。
  void _remove(String key) {
    final removed = _find(key);
    if (removed?.bookId case final String id) {
      unawaited(_removeUnprepared([id]));
    }
    state = state.copyWith(
      items: [
        for (final item in state.items)
          if (item.key != key) item,
      ],
    );
  }

  Future<void> _removeUnprepared(List<String> ids) async {
    final batch = Completer<void>();
    _batches.add(batch);
    final repository = ref.read(bookRepositoryProvider),
        delete = ref.read(deleteBooksProvider);
    try {
      final pending = <String>[];
      for (final id in ids) {
        final book = await repository.findById(id);
        if (book?.status == BookStatus.preparing) pending.add(id);
      }
      if (pending.isNotEmpty) {
        await delete.run(pending, now: DateTime.now().toUtc());
      }
    } finally {
      _batches.remove(batch);
      if (ref.mounted &&
          _batches.isEmpty &&
          _selections.isEmpty &&
          state.running) {
        state = state.copyWith(running: false);
      }
      batch.complete();
    }
  }

  void _update(String key, ImportItem updated) {
    state = state.copyWith(
      items: [for (final item in state.items) item.key == key ? updated : item],
    );
  }
}

final importProvider = NotifierProvider<ImportViewModel, ImportState>(
  ImportViewModel.new,
);

/// 字节数 → 「12.4 MB」。
String _formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '未知大小';
  const unit = 1024;
  if (bytes < unit) return '$bytes B';
  if (bytes < unit * unit) return '${(bytes / unit).toStringAsFixed(1)} KB';
  if (bytes < unit * unit * unit) {
    return '${(bytes / unit / unit).toStringAsFixed(1)} MB';
  }
  return '${(bytes / unit / unit / unit).toStringAsFixed(2)} GB';
}

/// 供界面显示文件体积。
String formatFileSize(int? bytes) => _formatBytes(bytes);
