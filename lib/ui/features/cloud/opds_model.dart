import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/cloud/cloud_store.dart';
import '../../../data/cloud/downloads.dart';
import '../../../data/cloud/opds/opds_file.dart';
import '../../../data/cloud/opds/opds_repository.dart';
import '../../../data/cloud/opds/opds_source.dart';
import '../../../domain/models/book.dart';
import '../../../domain/models/book_group.dart';
import '../../../domain/models/opds_catalog.dart';

/// 每级目录只保留已经看过的分页。返回时复用分组和滚动位置，
/// 不按 URL 的父目录猜测导航层级，搜索结果也能回到原来的分类。
class OpdsPage {
  OpdsPage(
    this.first, {
    OpdsSearch? inherited,
    this.query = '',
    this.queryField,
    this.offset = 0,
    this.focus,
  }) : search = query.isNotEmpty && inherited != null
           ? inherited
           : first.search ?? inherited {
    if (!fields.containsKey(queryField)) queryField = fields.keys.firstOrNull;
    append(first);
  }
  final OpdsCatalog first;
  final String? focus;
  bool get overview => first.pagedSection != null && focus == null;
  bool get _canPage =>
      first.pagedSection == null || first.pagedSection == focus;
  Uri? get previous => _canPage ? first.previous : null;
  String get title => focus ?? first.title;
  final OpdsSearch? search;
  final String query;
  String? queryField;
  static const _labels = {
    'title': '书名',
    'author': '作者',
    'subject': '分类',
    'publisher': '出版社',
    'identifier': '标识符',
    'series': '系列',
    'language': '语言',
    'contributor': '贡献者',
  };
  late final fields = <String?, String>{
    if (search == null ||
        search!.fields.isEmpty ||
        search!.fields.any(const {'query', 'q', 'searchTerms'}.contains))
      null: '综合',
    for (final key in search?.fields ?? const <String>[])
      if (_labels.containsKey(key)) key: _labels[key]!,
  };
  double offset;
  final sections = <OpdsSection>[];
  final visited = <Uri>{};
  final _links = <OpdsSection, Set<Uri>>{};
  final _books = <OpdsSection, Set<Object>>{};
  Uri? next;
  void append(OpdsCatalog page) {
    visited.add(page.url);
    for (final group in page.sections) {
      if (focus != null && (group.title != focus || group.more != null)) {
        continue;
      }
      if (group.books.isEmpty &&
          group.navigation.isEmpty &&
          group.more == null) {
        continue;
      }
      // 单页目录只展示原始列表，避免为一次返回数千项的书库建立额外索引。
      if (page == first && (page.next == null || !_canPage)) {
        sections.add(group);
        continue;
      }
      // 同一板块跨页只保留一个标题。不同板块可以有同一本书，不能跨组去重。
      final existing = sections
          .where((s) => s.title == group.title && s.more == group.more)
          .firstOrNull;
      final target =
          existing ??
          OpdsSection(
            title: group.title,
            more: group.more,
            books: [],
            navigation: [],
          );
      if (existing == null) sections.add(target);
      final links = _links[target] ??= {};
      for (final link in group.navigation) {
        if (links.add(link.url)) target.navigation.add(link);
      }
      final books = _books[target] ??= {};
      for (final book in group.books) {
        // 部分受限书目只有简介，没有可用的书籍标识。保留它们供读者查看。
        final Object? id = book.identifier.isNotEmpty
            ? book.identifier
            : book.detail ??
                  book.files.firstOrNull?.url ??
                  book.untyped.firstOrNull;
        if (id == null || books.add(id)) {
          target.books.add(book);
        }
      }
    }
    next = !_canPage || visited.contains(page.next) ? null : page.next;
  }
}

class OpdsModel extends ChangeNotifier {
  OpdsModel(
    this.account,
    this.store,
    this.downloads, {
    this.publicBooks,
    required this.grid,
  }) : repo = account.catalog();
  final CloudAccount account;
  final CloudStore store;
  final CloudDownloads downloads;
  final Future<Set<String>> Function(Iterable<String>)? publicBooks;
  final OpdsRepository repo;
  final _stack = <OpdsPage>[];
  OpdsPage get page => _stack.last;
  OpdsBook? detail;
  OpdsFile? selected;
  bool grid;
  bool loading = false, more = false;
  String? error, moreError;
  Future<void> Function()? retry;
  bool _closed = false;
  int _revision = 0;
  OpdsFileClient? _probe;
  final _online = <String, Set<String>>{};
  final _local = <String, Set<String>>{};
  final _completed = <CloudDownload>{};
  // 列表可能只给详情地址，逐页漫画、多版本等入口要到详情才知道。
  // 列表按书目显示状态，详情再逐个核对格式与版本，不为状态图标请求详情。
  ({bool online, bool local}) status(OpdsBook book) {
    if (_online.isEmpty && _local.isEmpty ||
        book.identifier.isEmpty &&
            book.detail == null &&
            book.files.isEmpty &&
            book.untyped.isEmpty) {
      return (online: false, local: false);
    }
    final key = opdsBookKey(book);
    return (online: _online.containsKey(key), local: _local.containsKey(key));
  }

  bool get favorite => store.shelves(account.id).containsKey(page.first.url);
  bool linked(OpdsBook book, OpdsFile file) =>
      _online[opdsBookKey(book)]?.contains(opdsPath(book, file)) ?? false;
  bool downloaded(OpdsBook book, OpdsFile file) =>
      _local[opdsBookKey(book)]?.contains(opdsPath(book, file)) ?? false;
  CloudDownload? task(OpdsBook book, OpdsFile file) =>
      downloads.tasks[account.key(opdsPath(book, file))];

  Future<Book?> localCopy(OpdsEntry entry) async {
    final book = await downloads.localCopy(account, entry);
    if (book == null && !_closed) {
      final key = opdsBookKey(entry.bookInfo);
      final paths = _local[key];
      paths?.remove(entry.path);
      if (paths?.isEmpty == true) _local.remove(key);
      notifyListeners();
    }
    return book;
  }

  Future<void> initialize(Uri? address) async {
    final start = address ?? repo.client.root;
    // 旧任务里的 Book 是下载时的快照，之后可能已移入私密分组或被删除。
    // 初始状态只信当前书架，随后仅处理本次浏览期间刚完成的传输。
    _completed.addAll(downloads.tasks.values.where((task) => task.done));
    final results = await Future.wait([repo.browse(start), _refreshBooks()]);
    if (_closed) return;
    _stack.add(OpdsPage(results.first as OpdsCatalog));
    downloads.addListener(_downloadsChanged);
    _trackCompleted();
  }

  Future<void> _refreshBooks() async {
    final items = store.catalogBooks(account.id);
    if (items.isEmpty) return;
    final visible =
        await (publicBooks?.call(items.map((item) => item.book)) ??
            downloads.books.watchActiveBooks().first.then(
              (books) => books
                  .where(
                    (book) =>
                        book.groupId != privateGroupId &&
                        book.status == BookStatus.active,
                  )
                  .map((book) => book.id)
                  .toSet(),
            ));
    for (final item in items) {
      if (!visible.contains(item.book)) continue;
      final target = item.local ? _local : _online;
      (target[item.publication] ??= {}).add(item.path);
    }
  }

  void _downloadsChanged() {
    if (_closed) return;
    _trackCompleted();
    notifyListeners();
  }

  void _trackCompleted() {
    for (final item in downloads.tasks.values) {
      final entry = item.entry;
      if (item.account.id == account.id &&
          entry is OpdsEntry &&
          item.done &&
          _completed.add(item) &&
          item.book != null &&
          item.book!.groupId != privateGroupId) {
        (_local[opdsBookKey(entry.bookInfo)] ??= {}).add(entry.path);
      }
    }
  }

  Future<Uint8List> cover(Uri url, bool Function() wanted) =>
      repo.cover(url, wanted: wanted);
  Uint8List? cachedImage(Uri? url) => repo.cachedImage(url);
  Uint8List? cachedCover(OpdsBook book) => repo.cachedCover(book);

  void toggleGrid() {
    grid = !grid;
    notifyListeners();
  }

  void select(OpdsFile file) {
    selected = file;
    error = null;
    retry = null;
    notifyListeners();
  }

  bool back() {
    if (loading) {
      _cancel();
    } else if (detail != null) {
      detail = null;
      selected = null;
    } else if (_stack.length > 1) {
      _cancel();
      _stack.removeLast();
      moreError = null;
    } else {
      return false;
    }
    error = null;
    retry = null;
    notifyListeners();
    return true;
  }

  void _cancel() {
    _revision++;
    if (!_closed && (loading || more)) repo.cancelQueries();
    _probe?.close();
    _probe = null;
    loading = false;
    more = false;
  }

  Future<void> _run(Future<void Function()> Function() prepare) async {
    if (_closed) return;
    _cancel();
    final token = _revision;
    loading = true;
    error = null;
    retry = null;
    notifyListeners();
    try {
      final publish = await prepare();
      if (token == _revision && !_closed) publish();
    } catch (e) {
      if (token == _revision && !_closed) {
        error = cloudMessage(e);
        retry = () => _run(prepare);
      }
    } finally {
      if (token == _revision && !_closed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void showSection(OpdsSection section) {
    if (_closed || loading) return;
    _cancel();
    final current = page;
    _stack.add(
      OpdsPage(current.first, inherited: current.search, focus: section.title),
    );
    moreError = null;
    error = null;
    retry = null;
    notifyListeners();
  }

  Future<void> browse(Uri url, {bool refresh = false, String? focus}) =>
      _run(() async {
        final current = page;
        final data = await repo.browse(url, parent: current.first);
        final next = OpdsPage(
          data,
          focus: refresh ? current.focus : focus,
          inherited: current.search,
          query: refresh ? current.query : '',
          queryField: refresh ? current.queryField : null,
          offset: refresh ? current.offset : 0,
        );
        return () {
          if (refresh) _stack.removeLast();
          _stack.add(next);
          moreError = null;
        };
      });

  Future<void> search(String text) => _run(() async {
    final current = page;
    final field = current.queryField;
    final data = await repo.search(current.search!, text, field: field);
    final next = OpdsPage(
      data,
      inherited: current.search,
      query: text,
      queryField: field,
    );
    return () {
      if (current.query.isNotEmpty) _stack.removeLast();
      _stack.add(next);
      moreError = null;
    };
  });

  Future<void> openDetails(OpdsBook book) => _run(() async {
    final data = await repo.details(book);
    final choice =
        data.files.where((file) => linked(data, file)).firstOrNull ??
        data.files.where((file) => downloaded(data, file)).firstOrNull ??
        data.files.firstOrNull;
    return () {
      detail = data;
      selected = choice;
    };
  });

  Future<void> moreBooks() async {
    final url = page.next;
    if (_closed || more || loading || url == null || detail != null) return;
    final token = _revision;
    more = true;
    moreError = null;
    notifyListeners();
    try {
      final data = await repo.load(url);
      if (_closed || token != _revision) return;
      if (page.visited.contains(data.url)) {
        page.next = null;
      } else {
        page.visited.add(url);
        page.append(data);
      }
    } catch (e) {
      if (!_closed && token == _revision) moreError = cloudMessage(e);
    } finally {
      if (!_closed && token == _revision) {
        more = false;
        notifyListeners();
      }
    }
  }

  Future<void> favoritePage() => _run(() async {
    final title = page.first.title;
    await store.toggleShelf(
      account,
      page.first.url,
      title.isEmpty ? account.label : title,
    );
    return () {};
  });

  Future<OpdsEntry> checkOnline(OpdsEntry entry) async {
    final client = _probe = OpdsFileClient(
      account.catalog(),
      OpdsSource.from(entry),
      selected: entry,
    );
    try {
      return await client.probe();
    } finally {
      client.close();
      if (_probe == client) _probe = null;
    }
  }

  bool get probing => _probe != null;

  void cancelProbe() {
    _probe?.close();
    _probe = null;
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _cancel();
    repo.close();
    downloads.removeListener(_downloadsChanged);
    super.dispose();
  }
}
