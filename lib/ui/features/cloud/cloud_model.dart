import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../domain/models/book.dart';
import '../../../domain/models/book_group.dart';
import '../../../domain/repositories/book_repository.dart';

import '../../../app/di/app_providers.dart';
import '../../../data/cloud/cloud_store.dart';
import '../../../data/cloud/cloud_covers.dart';
import '../../../data/cloud/downloads.dart';
import '../../../data/cloud/online_book.dart';
import '../../../data/cloud/opds/opds_library.dart';
import '../../../data/cloud/opds/opds_source.dart';
import '../../../data/cloud/reader_contents.dart';
import '../../../data/cloud/webdav.dart';
import 'opds_model.dart';

final cloudProvider = FutureProvider<CloudModel>((ref) async {
  final contents =
      ref.watch(chapterContentRepositoryProvider) as ReaderContents;
  final books = ref.watch(bookRepositoryProvider);
  final imports = ref.watch(importBooksProvider);
  final database = ref.watch(appDatabaseProvider);
  final root = ref.watch(libraryRootPathProvider);
  final gate = ref.watch(libraryFileGateProvider);
  final prepare = ref.watch(prepareListeningContentProvider);
  final deletion = ref.watch(deleteBooksProvider);
  final store = await contents.cloudStore();
  if (!ref.mounted) throw const CloudError('网盘已关闭');
  final downloads = CloudDownloads(store, books, imports);
  final model = CloudModel(
    store,
    downloads,
    sharedStore: true,
    prepareChange: prepare,
    removeBook: (id) async {
      final result = await deletion.run([id], now: DateTime.now().toUtc());
      if (result.failedCount > 0) throw const CloudError('书籍清理未完成，请重试');
    },
    covers: CloudCovers(store, database, root, gate),
    publicBooks: (ids) => opdsPublicBooks(database, ids),
  );
  ref.onDispose(model.dispose);
  return model;
});

class CloudModel extends ChangeNotifier {
  CloudModel(
    this.store,
    this.downloads, {
    this.covers,
    this.sharedStore = false,
    this.prepareChange,
    this.removeBook,
    this.publicBooks,
  });
  final bool sharedStore;
  final Future<void> Function(String)? removeBook;
  final Future<void Function()> Function(String)? prepareChange;
  final CloudCovers? covers;
  final Future<Set<String>> Function(Iterable<String>)? publicBooks;
  final CloudStore store;
  final CloudDownloads downloads;
  CloudAccount? account;
  String path = '/';
  bool loading = false;
  String? error;
  List<DavEntry> files = [];
  int _version = 0;
  CloudConnection? _active;
  OpdsModel? catalog;
  OpdsModel? _opening;
  bool get openingCatalog => _opening != null;
  bool catalogGrid = true;
  List<String> favorites(String id) => store.favorites(id);
  bool get favorite => account != null && favorites(account!.id).contains(path);

  Future<void> browse(CloudAccount target, String directory) async {
    final request = ++_version;
    _opening?.dispose();
    _opening = null;
    _active?.client.close();
    loading = true;
    error = null;
    notifyListeners();
    try {
      final connection = await store.connect(target);
      try {
        if (request != _version) return;
        _active = connection;
        final entries = await connection.client.list(directory);
        if (request != _version) return;
        account = store.accounts[target.id] ?? target;
        files = entries;
        path = directory;
      } finally {
        await connection.close();
      }
    } catch (e) {
      if (request == _version) error = cloudMessage(e);
    } finally {
      if (request == _version) {
        loading = false;
        _active = null;
        notifyListeners();
      }
    }
  }

  Future<void> browseCatalog(
    CloudAccount target, {
    Uri? address,
    bool save = false,
  }) async {
    final request = ++_version;
    _opening?.dispose();
    _active?.client.close();
    _active = null;
    final next = _opening = OpdsModel(
      target,
      store,
      downloads,
      publicBooks: publicBooks,
      grid: catalogGrid,
    );
    loading = true;
    error = null;
    notifyListeners();
    try {
      await next.initialize(address);
      if (request != _version) return;
      if (save) {
        final original = store.accounts[target.id];
        await store.saveCatalog(target);
        if (original != null && original.url != target.url) {
          // 编辑地址后，不让旧下载任务的重试按钮继续使用原来的访问密钥。
          downloads.forget(target.id);
        }
      }
      if (request != _version) return;
      account = target;
      catalog = next;
      _opening = null;
    } catch (e) {
      if (request == _version) {
        if (save) rethrow;
        error = cloudMessage(e);
      }
    } finally {
      if (request == _version) {
        _opening?.dispose();
        _opening = null;
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> removeShelf(CloudAccount account, Uri url) async {
    if (loading) return;
    try {
      await store.toggleShelf(account, url, '');
    } catch (e) {
      error = cloudMessage(e);
    }
    notifyListeners();
  }

  void closeCatalog() {
    _version++;
    _opening?.dispose();
    _opening = null;
    if (catalog != null) catalogGrid = catalog!.grid;
    catalog?.dispose();
    catalog = null;
  }

  void home() {
    closeCatalog();
    _active?.client.close();
    _active = null;
    loading = false;
    account = null;
    path = '/';
    files = [];
    error = null;
    notifyListeners();
  }

  void up() {
    if (loading) {
      home();
      return;
    }
    if (path == '/') {
      home();
      return;
    }
    unawaited(browse(account!, p.posix.dirname(path)));
  }

  void toggle(String id, String directory) {
    store.toggle(id, directory);
    notifyListeners();
  }

  String nextName(bool baidu, {bool opds = false}) {
    final base = opds
        ? 'OPDS'
        : baidu
        ? '百度网盘'
        : 'WebDAV';
    final used = store.accounts.values
        .map((a) => a.label.toLowerCase())
        .toSet();
    var value = base;
    for (var n = 2; used.contains(value.toLowerCase()); n++) {
      value = '$base $n';
    }
    return value;
  }

  Future<void> save(CloudAccount value) async {
    if (downloads.busy(value.id)) throw const CloudError('请先完成或取消这个账号的下载');
    if (value.opds) {
      await browseCatalog(value, save: true);
      return;
    }
    final entries = await store.save(value);
    account = store.accounts[value.id];
    files = entries;
    path = '/';
    error = null;
    notifyListeners();
  }

  /// 只有用户选择“在线链接”后才写入书架。以来源去重，重开时重新查询文件版本。
  Future<Book> link(CloudAccount account, DavEntry entry) async {
    final source = 'cloud:${account.key(entry.path)}';
    final previous = await downloads.books.findByHash(source);
    if (previous?.groupId == privateGroupId) throw const CloudError('书架中已有此书');
    final name = entry.path == '/' ? account.label : entry.name;
    final info = entry is OpdsEntry ? entry.bookInfo : null;
    final book =
        previous ??
        Book(
          id: const Uuid().v4(),
          sourceHash: source,
          title: info?.title.isNotEmpty == true
              ? info!.title
              : entry.directory
              ? name
              : p.posix.basenameWithoutExtension(name),
          sourceFileName: name,
          author: info?.author ?? '',
          format: entry.directory
              ? BookFormat.cbz
              : BookFormat.fromCode(entry.ext.substring(1))!,
          sizeBytes: entry.size ?? 0,
          importedAt: DateTime.now().toUtc(),
        );
    if (entry is OpdsEntry) {
      await store.rememberOpds(book.id, account, entry);
    } else {
      store.rememberLink(book.id, account.id, entry);
    }
    if (previous == null) {
      try {
        await downloads.books.commitImport(
          ImportCommit(book: book, chapters: const []),
        );
      } catch (_) {
        store.forgetLink(book.id);
        rethrow;
      }
    }
    return book;
  }

  OnlineBook reader(String id, DavEntry? selected, String? image) {
    final link = store.link(id);
    final source =
        OnlineBook(
            store,
            link.account,
            selected ?? DavEntry(link.path, directory: link.directory),
            bookId: id,
            refresh:
                selected == null || selected is OpdsEntry && !selected.checked,
          )
          ..requestedImage = image
          // 刚在同一目录选了图片时，面板已经取过完整列表。
          ..listedImages =
              selected?.directory == true &&
                  account?.id == link.account.id &&
                  path == link.path
              ? files
              : null;
    covers?.attach(source);
    return source;
  }

  Future<void> remove(String id) async {
    if (downloads.busy(id)) throw const CloudError('请先完成或取消这个账号的下载');
    for (final bookId in store.linkedBooks(id)) {
      if (removeBook != null) {
        final book = await downloads.books.findById(bookId);
        if (book?.isOnline == true) {
          await removeBook!(bookId);
        } else {
          await store.forgetBook(bookId);
        }
        continue;
      }
      final resume = await prepareChange?.call(bookId);
      try {
        final book = await downloads.books.findById(bookId);
        if (book != null && book.isOnline) {
          await downloads.books.markRemoved(bookId, DateTime.now().toUtc());
        }
        store.forgetLink(bookId);
      } finally {
        resume?.call();
      }
    }
    await store.remove(id);
    downloads.forget(id);
    home();
  }

  @override
  void dispose() {
    closeCatalog();
    _active?.client.close();
    for (final task in downloads.tasks.values) {
      if (!task.done) task.cancel();
    }
    covers?.dispose();
    if (!sharedStore) store.close().ignore();
    super.dispose();
  }
}
