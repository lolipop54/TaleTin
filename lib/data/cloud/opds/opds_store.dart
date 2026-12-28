part of '../cloud_store.dart';

/// 收藏地址和取回书目的位置可能含密钥，和账号一样交给系统保护。
/// links、下载记录、缓存文件名只使用不含原始 URL 的来源摘要。
extension OpdsStore on CloudStore {
  Future<RemoteConnection<OpdsFileClient>> connectCatalogBook(
    CloudAccount account,
    RemoteEntry entry,
  ) async {
    final selected = entry is OpdsEntry ? entry : null;
    final source = selected == null
        ? await opdsSource(account, entry.path)
        : OpdsSource.from(selected);
    return RemoteConnection(
      OpdsFileClient(account.catalog(), source, selected: selected),
      null,
    );
  }

  Map<Uri, String> shelves(String id) =>
      Map.unmodifiable(_bookmarks[id] ?? const <Uri, String>{});

  Future<void> saveCatalog(CloudAccount account) async {
    if (!account.opds) throw const CloudError('书库类型不匹配');
    for (final other in accounts.values) {
      if (other.id != account.id &&
          other.label.toLowerCase() == account.label.toLowerCase()) {
        throw const CloudError('账号名称已存在');
      }
    }
    final old = accounts[account.id];
    if (old == null || old.url == account.url) {
      await _write(account);
      return;
    }
    final before = opdsRoot(old.url), after = opdsRoot(account.url);
    final bookmarks = <Uri, String>{
      for (final pair in shelves(account.id).entries)
        moveOpdsUrl(pair.key, before, after): pair.value,
    };
    await _write(account, shelves: bookmarks);
  }

  Future<void> toggleShelf(CloudAccount account, Uri url, String title) async {
    final current = accounts[account.id];
    if (current == null || current.url != account.url) {
      throw const CloudError('书库连接已更改');
    }
    final items = {...shelves(account.id)};
    if (items.remove(url) == null) {
      if (title.isEmpty) return;
      items[url] = title;
    }
    await _write(current, shelves: items);
  }

  Future<void> rememberOpds(
    String book,
    CloudAccount account,
    OpdsEntry entry,
  ) async {
    final data = <String, dynamic>{
      'root': account.url,
      ...OpdsSource.from(entry).toJson(),
    };
    final bytes = await protect('seal', utf8.encode(jsonEncode(data)));
    if (accounts[account.id]?.url != account.url) {
      throw const CloudError('书库连接已更改');
    }
    _db.execute('BEGIN');
    try {
      _recordCatalogBook(account, entry, book, sealed: bytes);
      rememberLink(book, account.id, entry);
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // 本地副本只需记录关联，不再保存一份含凭据的地址。账号移除时仅清除关联。
  void _recordCatalogBook(
    CloudAccount account,
    OpdsEntry entry,
    String book, {
    Uint8List? sealed,
  }) {
    _db.execute('INSERT OR REPLACE INTO opds_links VALUES (?,?,?,?,?,?)', [
      account.id,
      entry.path,
      sealed == null ? 1 : 0,
      opdsBookKey(entry.bookInfo),
      book,
      sealed,
    ]);
  }

  void rememberOpdsDownload(
    CloudAccount account,
    OpdsEntry entry,
    String book,
  ) => _recordCatalogBook(account, entry, book);

  Future<OpdsSource> opdsSource(CloudAccount account, String path) async {
    final row = _db.select(
      'SELECT sealed FROM opds_links WHERE account=? AND path=? AND local=0',
      [account.id, path],
    ).firstOrNull;
    if (row == null) throw const CloudError('请重新从书库选择这本书');
    final bytes = await protect('unseal', row['sealed'] as Uint8List);
    final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (data['root'] != account.url) {
      final before = opdsRoot(data['root'] as String);
      final after = opdsRoot(account.url);
      for (final key in ['feed', 'detail', 'file']) {
        if (data[key] case final String url) {
          data[key] = moveOpdsUrl(Uri.parse(url), before, after).toString();
        }
      }
    }
    return OpdsSource.restore(path, data);
  }

  /// 在书库页面统一取一次本机记录，不让每个书格分别查数据库。
  List<({String publication, String path, String book, bool local})>
  catalogBooks(String account) => [
    for (final row in _db.select(
      'SELECT publication,path,book,local FROM opds_links WHERE account=?',
      [account],
    ))
      (
        publication: row['publication'] as String,
        path: row['path'] as String,
        book: row['book'] as String,
        local: row['local'] == 1,
      ),
  ];
}
