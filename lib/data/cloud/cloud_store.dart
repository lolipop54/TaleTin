import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'openlist.dart';
import 'opds/opds_client.dart';
import 'opds/opds_file.dart';
import 'opds/opds_repository.dart';
import 'opds/opds_source.dart';
import 'opds/opds_urls.dart';
import 'remote_archive.dart';
import 'webdav.dart';

part 'opds/opds_store.dart';

enum CloudKind { webdav, baidu, opds }

class CloudAccount {
  CloudAccount({
    String? id,
    required this.label,
    this.url = '',
    this.username = '',
    this.password = '',
    bool baidu = false,
    CloudKind? kind,
    this.identity,
  }) : id = id ?? const Uuid().v4(),
       kind = kind ?? (baidu ? CloudKind.baidu : CloudKind.webdav);
  final String id, label, url, username, password;
  final CloudKind kind;
  bool get baidu => kind == CloudKind.baidu;
  bool get opds => kind == CloudKind.opds;
  OpdsRepository catalog() =>
      OpdsRepository(OpdsClient(opdsRoot(url), username, password));
  final String? identity;
  CloudAccount grant(BaiduGrant value) => CloudAccount(
    id: id,
    label: label,
    baidu: true,
    identity: identity,
    username: value.access,
    password: value.refresh,
  );
  CloudAccount identified(String value) => CloudAccount(
    id: id,
    label: label,
    url: url,
    username: username,
    password: password,
    kind: kind,
    identity: value,
  );
  String key(String path) => cloudKey(jsonEncode([id, path]));
}

typedef CloudConnection = RemoteConnection<DavClient>;

class RemoteConnection<T extends RemoteClient> {
  RemoteConnection(this.client, this.mount);
  final T client;
  final BaiduMount? mount;
  bool _closed = false;
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    client.close();
    await mount?.release();
  }
}

typedef Protector = Future<Uint8List> Function(String, Uint8List);
Future<Uint8List> protectAccount(String method, Uint8List input) async =>
    (await cloudChannel.invokeMethod<Uint8List>(method, input))!;

/// 独立于整库备份。数据库中只保存系统加密后的账号资料，不保存临时下载直链。
class CloudStore {
  CloudStore(
    this.folder, {
    this.cacheRoot,
    this.libraryRoot,
    this.protect = protectAccount,
    this.identityOf = baiduIdentity,
  });
  final Future<String> Function(String) identityOf;
  final Directory folder;
  final String? cacheRoot;
  final String? libraryRoot;
  final Protector protect;
  late final Database _db;
  final _mounts = <String, BaiduMount>{};
  final blocks = RemoteBlockCache();
  final _requests = <String, DavRequests>{};
  final _readers = <String, Set<Future<void> Function()>>{};
  void registerReader(String id, Future<void> Function() stop) =>
      (_readers[id] ??= {}).add(stop);
  void unregisterReader(String id, Future<void> Function() stop) {
    _readers[id]?.remove(stop);
    if (_readers[id]?.isEmpty == true) _readers.remove(id);
  }

  Future<void> forgetBook(String id) async {
    // 先撤销链接，封面队列就不会再开启同一本书。等在途缓存落盘后再删文件。
    forgetLink(id);
    final readers = _readers[id]?.toList() ?? [];
    await Future.wait([for (final stop in readers) stop()]);
    blocks.forget(id);
    if (readers.isNotEmpty) forgetLink(id);
  }

  final accounts = <String, CloudAccount>{};
  final _bookmarks = <String, Map<Uri, String>>{};
  bool _opened = false;
  Future<void> open() async {
    if (_opened) return;
    await folder.create(recursive: true);
    _db = sqlite3.open(p.join(folder.path, 'cloud.sqlite'));
    _opened = true;
    _db.execute(
      'CREATE TABLE IF NOT EXISTS accounts (id TEXT PRIMARY KEY, sealed BLOB NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS favorites (account TEXT, path TEXT, PRIMARY KEY(account,path))',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS reading (id TEXT PRIMARY KEY, account TEXT, data TEXT)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS downloads (id TEXT PRIMARY KEY, version TEXT, book TEXT, file TEXT)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS links (book TEXT PRIMARY KEY, account TEXT, path TEXT, directory INTEGER)',
    );
    // 列表不一定包含格式。分开记录书目摘要和所选入口，在线与本地可同时存在。
    _db.execute(
      'CREATE TABLE IF NOT EXISTS opds_links (account TEXT, path TEXT, '
      'local INTEGER, publication TEXT, book TEXT, sealed BLOB, '
      'PRIMARY KEY(account,path,local))',
    );
    for (final row in _db.select('SELECT * FROM accounts')) {
      final bytes = await protect('unseal', row['sealed'] as Uint8List);
      final json = jsonDecode(utf8.decode(bytes)) as Map;
      final id = row['id'] as String;
      accounts[id] = CloudAccount(
        id: id,
        label: json['name'],
        // 已有账号只含 baidu 布尔值，沿用账号 ID、书架来源和缓存键。
        baidu: json['baidu'] == true,
        kind: json['kind'] == 'opds' ? CloudKind.opds : null,
        identity: json['identity'],
        url: json['url'],
        username: json['user'],
        password: json['password'],
      );
      if (accounts[id]!.opds) {
        _bookmarks[id] = {
          for (final entry in (json['shelves'] as Map? ?? const {}).entries)
            Uri.parse(entry.key as String): entry.value as String,
        };
      }
    }
  }

  Future<void> _write(CloudAccount a, {Map<Uri, String>? shelves}) async {
    final previous = accounts[a.id];
    final bookmarks = _bookmarks[a.id];
    final bytes = utf8.encode(
      jsonEncode({
        'name': a.label,
        'baidu': a.baidu,
        if (a.opds) 'kind': a.kind.name,
        if (a.opds)
          'shelves': {
            for (final entry
                in (shelves ?? _bookmarks[a.id] ?? const <Uri, String>{})
                    .entries)
              entry.key.toString(): entry.value,
          },
        'identity': a.identity,
        'url': a.url,
        'user': a.username,
        'password': a.password,
      }),
    );
    final value = await protect('seal', bytes);
    // 加密期间用户可能返回并移除、修改书库。旧收藏写入不能恢复已经删除的账号。
    if (a.opds &&
        (previous != accounts[a.id] || bookmarks != _bookmarks[a.id])) {
      throw const CloudError('书库连接已更改，请重试');
    }
    _db.execute('INSERT OR REPLACE INTO accounts VALUES(?,?)', [a.id, value]);
    accounts[a.id] = a;
    if (shelves != null) _bookmarks[a.id] = shelves;
  }

  Future<RemoteConnection<RemoteClient>> connectBook(
    CloudAccount account,
    RemoteEntry entry,
  ) async {
    if (!account.opds) return connect(account);
    return connectCatalogBook(account, entry);
  }

  Future<CloudConnection> connect(CloudAccount a) async {
    if (a.opds) throw const CloudError('请从书库选择书籍');
    if (!a.baidu) {
      return CloudConnection(
        DavClient(
          a.url,
          a.username,
          a.password,
          requests: _requests.putIfAbsent(a.id, DavRequests.new),
        ),
        null,
      );
    }
    if (!includeOpenList) throw const CloudError('当前版本未包含百度网盘');
    final current = accounts[a.id] ?? a;
    final mount = _mounts.putIfAbsent(
      a.id,
      () => BaiduMount(a.id, (grant) async {
        final old = accounts[a.id];
        if (old != null &&
            (old.username != grant.access || old.password != grant.refresh)) {
          await _write(old.grant(grant));
        }
      }),
    );
    final client = await mount.acquire((
      access: current.username,
      refresh: current.password,
    ));
    return CloudConnection(client, mount);
  }

  /// 旧版本仅保存了令牌。首次再添加时补查一次身份，避免为同一网盘创建第二套链接。
  Future<CloudAccount> identify(CloudAccount incoming) async {
    if (!incoming.baidu) return incoming;
    final original = accounts[incoming.id];
    final identity =
        original?.username == incoming.username && original?.identity != null
        ? original!.identity!
        : await identityOf(incoming.username);
    for (final old in accounts.values.where((a) => a.baidu).toList()) {
      String? previous = old.identity;
      if (previous == null) {
        if (old.username == incoming.username ||
            old.password == incoming.password) {
          previous = identity;
        } else {
          try {
            previous = await identityOf(old.username);
          } on CloudError {
            // 旧授权可能已轮换。让原挂载刷新令牌，再查一次，不覆盖旧账号。
            final connection = await connect(old);
            await connection.close();
            previous = await identityOf(accounts[old.id]!.username);
          }
        }
        await _write((accounts[old.id] ?? old).identified(previous));
      }
      if (old.id == incoming.id && previous != identity) {
        throw const CloudError('请使用原百度账号重新授权');
      }
      if (old.id != incoming.id && previous == identity) {
        throw CloudError('该百度账号已连接为「${old.label}」');
      }
    }
    return incoming.identified(identity);
  }

  Future<List<DavEntry>> save(CloudAccount account) async {
    if (accounts.values.any(
      (a) =>
          a.id != account.id &&
          a.label.toLowerCase() == account.label.toLowerCase(),
    )) {
      throw const CloudError('账号名称已存在');
    }
    account = await identify(account);
    await _mounts[account.id]?.stop();
    _mounts.remove(account.id);
    _requests.remove(account.id);
    // 测试完成前保留旧账号。测试中的令牌轮换也要随结果一起保存。
    var candidate = account;
    var committed = false;
    final test = account.baidu
        ? BaiduMount(account.id, (grant) async {
            candidate = candidate.grant(grant);
            if (committed) await _write(candidate);
          })
        : null;
    final connection = test == null
        ? await connect(account)
        : CloudConnection(
            await test.acquire((
              access: account.username,
              refresh: account.password,
            )),
            test,
          );
    try {
      final List<DavEntry> entries;
      try {
        entries = await connection.client.list('/');
      } finally {
        await connection.close();
      }
      await _write(candidate);
      committed = true;
      // 授权后的首屏直接用校验账号时读到的根目录，后续点击也复用同一挂载。
      if (test != null) _mounts[account.id] = test;
      return entries;
    } finally {
      if (!committed) await test?.stop();
    }
  }

  Future<void> remove(String id) async {
    await _mounts[id]?.stop();
    _mounts.remove(id);
    _requests.remove(id);
    _db.execute('DELETE FROM accounts WHERE id=?', [id]);
    _db.execute('DELETE FROM favorites WHERE account=?', [id]);
    _db.execute('DELETE FROM reading WHERE account=?', [id]);
    _db.execute('DELETE FROM opds_links WHERE account=?', [id]);
    _bookmarks.remove(id);
    accounts.remove(id);
    blocks.clear();
  }

  List<String> favorites(String id) => _db
      .select('SELECT path FROM favorites WHERE account=? ORDER BY path', [id])
      .map((r) => r['path'] as String)
      .toList();
  void toggle(String id, String path) {
    _db.execute(
      favorites(id).contains(path)
          ? 'DELETE FROM favorites WHERE account=? AND path=?'
          : 'INSERT INTO favorites VALUES(?,?)',
      [id, path],
    );
  }

  void rememberLink(String book, String account, RemoteEntry entry) {
    _db.execute('INSERT OR REPLACE INTO links VALUES(?,?,?,?)', [
      book,
      account,
      entry.path,
      entry.directory ? 1 : 0,
    ]);
  }

  ({CloudAccount account, String path, bool directory}) link(String book) {
    final row = _db.select('SELECT * FROM links WHERE book=?', [
      book,
    ]).firstOrNull;
    final account = row == null ? null : accounts[row['account']];
    if (account == null || row == null) {
      throw const CloudError('这本书的网盘账号已移除，请重新连接并选择书籍');
    }
    return (
      account: account,
      path: row['path'] as String,
      directory: row['directory'] == 1,
    );
  }

  List<String> linkedBooks(String id) => _db
      .select('SELECT book FROM links WHERE account=?', [id])
      .map((r) => r['book'] as String)
      .toList();

  void forgetLink(String book) {
    _db.execute(
      'DELETE FROM opds_links WHERE local=0 AND (account,path) IN (SELECT account,path FROM links WHERE book=?)',
      [book],
    );
    _db.execute('DELETE FROM links WHERE book=?', [book]);
    _db.execute('DELETE FROM reading WHERE id=?', [book]);
  }

  Map<String, dynamic> reading(String id) {
    final row = _db.select('SELECT data FROM reading WHERE id=?', [
      id,
    ]).firstOrNull;
    return row == null ? {} : jsonDecode(row['data']) as Map<String, dynamic>;
  }

  void saveReading(String id, String account, Map<String, dynamic> value) =>
      _db.execute('INSERT OR REPLACE INTO reading VALUES(?,?,?)', [
        id,
        account,
        jsonEncode(value),
      ]);

  ({String book, String file, String? version})? local(String id) {
    final row = _db.select('SELECT * FROM downloads WHERE id=?', [
      id,
    ]).firstOrNull;
    return row == null
        ? null
        : (
            book: row['book'] as String,
            file: row['file'] as String,
            version: row['version'] as String?,
          );
  }

  void remember(String id, RemoteEntry entry, String book, String file) =>
      _db.execute('INSERT OR REPLACE INTO downloads VALUES(?,?,?,?)', [
        id,
        entry.version,
        book,
        file,
      ]);

  Future<void> close() async {
    for (final mount in _mounts.values) {
      await mount.stop();
    }
    blocks.clear();
    if (_opened) _db.close();
  }
}
