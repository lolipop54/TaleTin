import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/io/remote_picture.dart';
import 'remote_picture_download.dart';

enum PictureStatus { idle, queued, ready, failed, confirmHost }

/// 在线章节先于全书清单可用。这里只登记地址，不持有网盘连接或凭证。
class RemotePictureCatalog {
  RemotePictureCatalog(this.digest);
  final String digest;
  final _urls = <String, Uri>{};
  void Function(Map<String, Uri>)? _onAdded;

  void add(Iterable<String> addresses) => merge(prepare(addresses));

  // 整书可能包含数千个地址。扫描和恢复索引的工作线程提前完成校验与摘要计算。
  static Map<String, Uri> prepare(Iterable<Object?> addresses) {
    final result = <String, Uri>{};
    for (final raw in addresses) {
      final uri = raw is String ? RemotePicture.address(raw) : null;
      if (uri != null) result[RemotePicture.resource(uri)] = uri;
    }
    return result;
  }

  void merge(Map<String, Uri> prepared) {
    if (prepared.isEmpty) return;
    final added = {
      for (final item in prepared.entries)
        if (!_urls.containsKey(item.key)) item.key: item.value,
    };
    if (added.isEmpty) return;
    _urls.addAll(added);
    _onAdded?.call(added);
  }
}

/// 书架级队列。离开阅读页只会释放绘图订阅；全应用最多三个下载占用连接。
class RemotePictureLibrary {
  RemotePictureLibrary(
    this.libraryRoot,
    this.cacheRoot, {
    this.download = RemotePictureDownload.new,
    this.onlineCatalog,
  });
  final String libraryRoot, cacheRoot;
  final RemotePictureDownload Function() download;
  final RemotePictureCatalog? Function(String id)? onlineCatalog;
  final _books = <(String, int), BookRemotePictures>{};
  var _running = 0;
  bool _closed = false;
  Future<void>? _clearing, _resuming;

  BookRemotePictures book(String id, int version) {
    final catalog = onlineCatalog?.call(id);
    final key = (id, version);
    final previous = _books[key];
    if (previous != null) {
      if (catalog == null || identical(previous._online, catalog)) {
        return previous;
      }
      // 同一阅读记录重新打开时，远端文件可能已替换。重新核验授权版本。
      previous._retire();
    }
    return _books[key] = BookRemotePictures._(this, id, version, catalog);
  }

  Future<void> resume(Future<bool> Function(String, int) isCurrent) {
    if (_clearing != null) return Future.value();
    return _resuming ??= _resume(isCurrent)
        .whenComplete(() => _resuming = null);
  }

  Future<void> _resume(Future<bool> Function(String, int) isCurrent) async {
    final root = Directory(p.join(cacheRoot, 'remote-pictures'));
    if (!await root.exists()) return;
    await for (final bookDir in root.list(followLinks: false)) {
      if (_closed) return;
      if (bookDir is! Directory) continue;
      final id = p.basename(bookDir.path);
      await for (final dir in bookDir.list(followLinks: false)) {
        if (_closed) return;
        if (dir is! Directory) continue;
        final version = int.tryParse(p.basename(dir.path));
        if (version == null ||
            !await File(p.join(dir.path, 'grant.json')).exists()) {
          continue;
        }
        if (await isCurrent(id, version) && !_closed && _clearing == null) {
          await book(id, version).open();
        }
      }
    }
  }

  void _pump() {
    if (_closed || _clearing != null) return;
    while (_running < 3) {
      BookRemotePictures? book;
      for (final candidate in _books.values) {
        final next = candidate._next;
        if (next == null) continue;
        book ??= candidate;
        if (candidate._visible.containsKey(next)) {
          book = candidate;
          break;
        }
      }
      if (book == null) return;
      final key = book._next!;
      book._pending.remove(key);
      _running++;
      unawaited(
        book._fetch(key).whenComplete(() {
          _running--;
          _pump();
        }),
      );
    }
  }

  void dispose() {
    _closed = true;
    for (final book in _books.values) {
      book._retire();
    }
    _books.clear();
  }

  Future<void> clearCache() =>
      _clearing ??= _clearCache().whenComplete(() => _clearing = null);

  Future<void> _clearCache() async {
    final books = _books.values.toList();
    for (final book in books) {
      book._stop();
    }
    // 先等已开始的读盘和写盘结束，再删整个插图目录，包括未打开书籍的旧缓存。
    await Future.wait([
      if (_resuming case final scan?)
        scan.then<void>((_) {}, onError: (Object _) {}),
      for (final book in books) ...[
        book._writes,
        if (book._opening case final read?)
          read.then<void>((_) {}, onError: (Object _) {}),
      ],
    ]);
    final root = Directory(p.join(cacheRoot, 'remote-pictures'));
    var cleared = false;
    try {
      if (await root.exists()) await root.delete(recursive: true);
      cleared = true;
    } finally {
      for (final book in books) {
        book._forgetCache(reload: !cleared);
      }
    }
  }

  Future<void> invalidate(String id) async {
    for (final key in _books.keys.where((k) => k.$1 == id).toList()) {
      final book = _books.remove(key)!;
      book._retire();
      await book._writes;
    }
  }
}

class BookRemotePictures {
  BookRemotePictures._(this.library, this.id, this.version, this._online);
  final RemotePictureCatalog? _online;
  final RemotePictureLibrary library;
  final String id;
  final int version;
  late final directory = pictureCacheDir(library.cacheRoot, id, version);
  late final _grant = File(p.join(directory, 'grant.json'));
  final _states = <String, ValueNotifier<PictureStatus>>{};
  // 同一份已发布文件沿用同一个对象，清除并重新下载会得到新的图片缓存键。
  final _cached = <String, File>{};
  // 早于完整目录打开时，还不知道已有缓存中的哪些图片属于当前版本。
  final _unmatched = <String, File>{};
  final _pending = <String>{}, _single = <String>{};
  final _active = <String, RemotePictureDownload>{};
  final _redirect = <String, String>{}, _paused = <String, String>{};
  final _singleRedirects = <String, Set<String>>{};
  final errors = <String, String>{};
  String? get _next => _paused.isEmpty
      ? _pending.firstOrNull
      : _pending.where((key) => !_paused.containsKey(host(key))).firstOrNull;
  String? redirectedHost(String key) => _redirect[key] ?? _paused[host(key)];
  Iterable<String> get waitingKeys => _redirect.keys;
  final _visible = <String, int>{};
  final _urls = <String, Uri>{};
  Set<String> _hosts = {};
  String _digest = '';
  int _generation = 0;
  bool _all = false;
  bool _retired = false;
  Future<void>? _opening;
  bool _opened = false;
  bool get opened => _opened;
  Future<void> _writes = Future.value();
  Iterable<String> get sources => _urls.values.map((u) => u.host).toSet();
  int get count => _urls.length;
  int get completed => _cached.length;
  int get failed => _failures.length;
  final _failures = <String>{};
  String? host(String key) => _urls[key]?.host;
  File? cachedFile(String key) => _retired ? null : _cached[key];

  File file(String key) {
    if (!RemotePicture.isResource(key)) throw ArgumentError('无效的图片编号');
    return File(p.join(directory, key.substring(RemotePicture.prefix.length)));
  }

  ValueNotifier<PictureStatus> state(String key) => _states.putIfAbsent(
    key,
    () => ValueNotifier(
      _cached.containsKey(key)
          ? PictureStatus.ready
          : redirectedHost(key) != null
          ? PictureStatus.confirmHost
          : _failures.contains(key)
          ? PictureStatus.failed
          : _pending.contains(key) || _active.containsKey(key)
          ? PictureStatus.queued
          : PictureStatus.idle,
    ),
  );
  void _status(String key, PictureStatus value) {
    _states[key]?.value = value;
  }

  Future<void> open() {
    final clearing = library._clearing;
    if (clearing != null) return clearing.then((_) => open());
    return _opening ??= _read()
        .then<void>((_) {
          _opened = true;
        })
        .onError((Object e, StackTrace s) {
          _opening = null;
          Error.throwWithStackTrace(e, s);
        });
  }

  /// 阅读预读只等待本地清单。清单读取失败时，仍由当前图格提供重试入口。
  Future<void> prepareNearby(Iterable<String> keys) async {
    if (!opened) {
      try {
        await open();
      } on Exception {
        return;
      }
    }
    prioritizeNearby(keys);
  }

  Future<void> _read() async {
    final path = p.join(
      library.libraryRoot,
      id,
      'content',
      '$version',
      'manifest.json',
    );
    final online = _online;
    final (digest, urls) = online == null
        ? await _readPictureCatalog(path)
        : (online.digest, online._urls);
    if (library._closed || _retired) return;
    _digest = digest;
    _urls.addAll(urls);
    online?._onAdded = (added) {
      _urls.addAll(added);
      for (final key in added.keys) {
        if (_unmatched.remove(key) case final cached?) {
          _cached[key] = cached;
          _status(key, PictureStatus.ready);
        }
      }
      // 扫描后发现的图片仍须核对已同意的域名。未授权的新网站只显示占位。
      _enqueue(added.keys);
    };
    if (!await Directory(directory).exists()) return;
    await for (final entry in Directory(directory).list(followLinks: false)) {
      if (entry is! File) continue;
      final key = RemotePicture.prefix + p.basename(entry.path);
      if (_urls.containsKey(key)) {
        _cached[key] = entry;
        _status(key, PictureStatus.ready);
      } else if (online != null && RemotePicture.isResource(key)) {
        _unmatched[key] = entry;
      }
    }
    if (await _grant.exists()) {
      final Object? data;
      try {
        data = jsonDecode(await _grant.readAsString());
      } on FormatException {
        return;
      }
      if (digest.isNotEmpty &&
          data is Map &&
          data['digest'] == digest &&
          data['hosts'] is List &&
          data['single'] is List) {
        _hosts = (data['hosts'] as List).whereType<String>().toSet();
        _single.addAll(
          (data['single'] as List).whereType<String>().where(
            online == null ? _urls.containsKey : RemotePicture.isResource,
          ),
        );
        if (data['redirects'] case final Map routes) {
          for (final entry in routes.entries) {
            if (_single.contains(entry.key) && entry.value is List) {
              _singleRedirects[entry.key as String] = (entry.value as List)
                  .whereType<String>()
                  .toSet();
            }
          }
        }
        _all = data['all'] == true;
        _enqueue(_all ? _urls.keys : _single);
      }
    }
  }

  Future<void> _serialize(Future<void> Function() action) {
    final next = _writes.then((_) => action());
    _writes = next.catchError((Object _) {});
    return next;
  }

  Future<void> allow(
    String key, {
    required bool all,
    Set<String>? displayedHosts,
  }) => _serialize(() async {
    if (library._clearing != null) return;
    await open();
    final uri = _urls[key];
    if (uri == null || library._closed || _retired) return;
    // 扫描可能在确认弹窗显示期间发现新网站。只把读者实际看过的来源
    // 纳入整书授权，之后的“仅加载此图”也不能顺带授权同网站的其它图片。
    final hosts = {
      if (_all || !all) ..._hosts,
      if (all) ...(displayedHosts ?? sources) else if (!_all) uri.host,
    };
    final single = {..._single, if (!all) key};
    await _saveGrant(hosts, single, all || _all, _singleRedirects);
    _hosts = hosts;
    _single.addAll(single);
    _all |= all;
    _enqueue([key, if (all) ..._urls.keys]);
  });

  Future<void> _saveGrant(
    Set<String> hosts,
    Set<String> single,
    bool all,
    Map<String, Set<String>> routes,
  ) async {
    await _grant.parent.create(recursive: true);
    final temporary = File('${_grant.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'digest': _digest,
        'hosts': hosts.toList(),
        'all': all,
        'single': single.toList(),
        'redirects': {for (final e in routes.entries) e.key: e.value.toList()},
      }),
      flush: true,
    );
    await temporary.rename(_grant.path);
  }

  Future<void> approveRedirect(String key, String target) =>
      _serialize(() async {
        if (_retired ||
            library._closed ||
            library._clearing != null ||
            redirectedHost(key) != target ||
            !permitted(key)) {
          return;
        }
        final all = _allFor(key);
        final hosts = {..._hosts, if (all) target};
        final routes = {
          ..._singleRedirects,
          if (!all) key: {...?_singleRedirects[key], target},
        };
        await _saveGrant(hosts, _single, _all, routes);
        _hosts = hosts;
        _singleRedirects
          ..clear()
          ..addAll(routes);
        final retry = _redirect.keys
            .where(
              (k) => _redirect[k] == target && (k == key || all && _allFor(k)),
            )
            .toList();
        for (final k in retry) {
          _redirect.remove(k);
        }
        if (all) _paused.removeWhere((_, host) => host == target);
        _enqueue([...retry, ..._pending]);
      });

  bool _allFor(String key) => _all && _hosts.contains(host(key));
  bool permitted(String key) =>
      _allFor(key) ||
      (_single.contains(key) &&
          _urls.containsKey(key) &&
          (_all || _hosts.contains(host(key))));
  void retry(String key) {
    if (permitted(key)) _enqueue([key]);
  }

  // 系统可能在阅读期间回收应用缓存。让当前格子重新提供下载入口。
  Future<void> discardUnreadable(String key) => _serialize(() async {
    if (_retired || library._clearing != null || !_cached.containsKey(key)) {
      return;
    }
    final cached = file(key);
    try {
      if (await cached.exists()) await cached.delete();
    } on FileSystemException {
      // 下一次合法下载仍通过临时文件替换目标。
    }
    _cached.remove(key);
    if (permitted(key)) _failures.add(key);
    _status(key, permitted(key) ? PictureStatus.failed : PictureStatus.idle);
  });

  void visible(String key, bool show) {
    final n = (_visible[key] ?? 0) + (show ? 1 : -1);
    if (n <= 0) {
      _visible.remove(key);
    } else {
      _visible[key] = n;
    }
    if (show && _pending.contains(key)) _prioritize();
  }

  // 只调整已授权且仍在队列里的图片。当前可见图片优先，其次是正要读到的页。
  void prioritizeNearby(Iterable<String> keys) {
    final nearby = keys.where(_pending.contains).toSet();
    if (nearby.isNotEmpty) _prioritize(nearby);
  }

  void _prioritize([Set<String> nearby = const {}]) {
    final order = [
      ..._pending.where(_visible.containsKey),
      ...nearby.where((key) => !_visible.containsKey(key)),
      ..._pending.where((k) => !_visible.containsKey(k) && !nearby.contains(k)),
    ];
    _pending
      ..clear()
      ..addAll(order);
  }

  void _enqueue(Iterable<String> keys) {
    if (_retired || library._closed || library._clearing != null) return;
    for (final key in keys) {
      if (!permitted(key) ||
          _cached.containsKey(key) ||
          _active.containsKey(key)) {
        continue;
      }
      _pending.add(key);
      _failures.remove(key);
      errors.remove(key);
      _status(key, PictureStatus.queued);
    }
    _prioritize();
    library._pump();
  }

  Future<void> _fetch(String key) async {
    final generation = _generation;
    final request = _active[key] = library.download();
    bool current() => _generation == generation && !library._closed;
    try {
      final Uint8List bytes = await request.fetch(
        _urls[key]!,
        _allFor(key) ? _hosts : {_urls[key]!.host, ...?_singleRedirects[key]},
      );
      if (!current()) return;
      // 发布、撤销和清缓存按顺序执行，迟到的响应不能恢复已经清掉的图片。
      await _serialize(() async {
        if (!current()) return;
        final target = file(key);
        final tmp = File('${target.path}.part');
        try {
          await tmp.writeAsBytes(bytes);
          if (!current()) return;
          await tmp.rename(target.path);
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
        _cached[key] = target;
        _status(key, PictureStatus.ready);
      });
    } on PictureRedirect catch (e) {
      if (current()) {
        // 同一图床的第一批请求可能同时返回；已经同意的新域名直接重试。
        if ((_allFor(key) ? _hosts : _singleRedirects[key] ?? {}).contains(
          e.host,
        )) {
          _pending.add(key);
        } else {
          _redirect[key] = e.host;
          if (_allFor(key)) _paused[host(key)!] = e.host;
          for (final k in _states.keys) {
            if (!_cached.containsKey(k) && redirectedHost(k) != null) {
              _status(k, PictureStatus.confirmHost);
            }
          }
        }
      }
    } catch (e) {
      if (current()) {
        errors[key] = switch (e) {
          FormatException() => e.message,
          HandshakeException() => '图片网站的安全连接未通过验证',
          FileSystemException() => '无法保存插图缓存',
          _ => '插图下载失败，请检查网络',
        };
        _failures.add(key);
        _status(key, PictureStatus.failed);
      }
    } finally {
      if (identical(_active[key], request)) _active.remove(key);
      request.cancel();
    }
  }

  void _retire() {
    _retired = true;
    _online?._onAdded = null;
    _stop();
  }

  void _stop() {
    _generation++;
    _pending.clear();
    _failures.clear();
    _paused.clear();
    _redirect.clear();
    errors.clear();
    final active = _active.values.toList();
    _active.clear();
    for (final request in active) {
      request.cancel();
    }
  }

  void _forgetCache({required bool reload}) {
    _hosts.clear();
    _single.clear();
    _singleRedirects.clear();
    _all = false;
    _cached.clear();
    _unmatched.clear();
    // 书的插图清单仍然有效。只有删除中断才需要重新核对磁盘上剩余的文件。
    if (reload) {
      _opening = null;
      _opened = false;
    }
    for (final state in _states.values) {
      state.value = PictureStatus.idle;
    }
  }
}

// 与在线清单的增量监听隔开，工作线程只收到文件路径，不携带下载队列和 Future。
Future<(String, Map<String, Uri>)> _readPictureCatalog(String path) =>
    Isolate.run(() {
      final manifest = jsonDecode(File(path).readAsStringSync()) as Map;
      final index = manifest['sourceIndex'] as Map?;
      final result = RemotePictureCatalog.prepare(
        index?['remotePictures'] as List? ?? const [],
      );
      return (index?['sourceDigest'] as String? ?? '', result);
    });
