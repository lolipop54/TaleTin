import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../../../domain/models/book.dart';
import '../../../domain/models/opds_catalog.dart';
import '../remote_file.dart';
import 'opds_client.dart';
import 'opds_komga.dart';
import 'opds_parser.dart';
import 'opds_urls.dart';

/// 目录和封面分别使用连接池。快速翻页时缩略图不能挡住下一个搜索。
/// 阅读和下载各自持有连接，不会随浏览面板关闭。
class OpdsRepository {
  OpdsRepository(this._client);
  OpdsClient _client;
  OpdsClient get client => _client;
  OpdsClient? _images;
  void cancelQueries() {
    if (_closed) return;
    final previous = _client;
    _client = previous.fork();
    previous.close();
  }

  final _searches = <Uri, OpdsSearch>{};

  Future<OpdsCatalog> load(Uri url) async {
    final doc = await client.document(url);
    return _parse(doc.url, doc.bytes);
  }

  // 只有进入目录时整理浏览入口，翻页、读取单书和重开书架书籍不额外请求。
  Future<OpdsCatalog> browse(Uri url, {OpdsCatalog? parent}) async =>
      komgaCatalog(await load(url), load, parent: parent);

  static Future<OpdsCatalog> _parse(Uri url, Uint8List bytes) async {
    // 大列表在后台解码、整理和提取简介，小型导航页避免启动 isolate。
    if (bytes.length < 32 * 1024) return parseOpds(url, bytes);
    return Isolate.run(() => parseOpds(url, bytes));
  }

  Future<OpdsCatalog> search(
    OpdsSearch target,
    String keyword, {
    String? field,
  }) async {
    final connection = client;
    var search = target;
    if (target.description) {
      final address = opdsUrl(target.base, target.href);
      if (address == null) throw const CloudError('搜索地址无效');
      final saved = _searches[address];
      if (saved != null) {
        search = saved;
      } else {
        final doc = await client.document(address);
        search = parseSearchDescription(doc.url, doc.bytes);
        _searches[address] = search;
      }
    }
    if (connection != client) throw const CloudError('搜索已取消');
    return load(opdsSearchUrl(search, keyword, field: field));
  }

  Future<OpdsBook> details(OpdsBook book) async {
    final connection = client;
    var item = book;
    final target = book.detail;
    if (target != null && target != book.origin) {
      try {
        final extra = (await load(target)).books.singleOrNull;
        if (extra != null) item = book.withDetails(extra);
      } on Exception {
        // 列表中已有可用文件而详情暂时不可用时，用户仍可用原链接打开。
        if (book.files.isEmpty && book.untyped.isEmpty) rethrow;
      }
    }
    if (item.untyped.isEmpty) return item;
    final found = <OpdsFile>[];
    Object? failure;
    for (final url in item.untyped) {
      if (connection != client) throw const CloudError('查询已取消');
      try {
        final file = await _identify(url);
        if (file != null) found.add(file);
      } on Exception catch (e) {
        failure = e;
      }
    }
    if (found.isEmpty && failure != null && item.files.isEmpty) throw failure;
    if (found.isEmpty) return item;
    return item.withDetails(
      OpdsBook(
        origin: item.origin,
        identifier: item.identifier,
        title: item.title,
        files: found,
      ),
    );
  }

  // 仅在进入详情且目录没有给出文件类型时探测。先看响应头，服务器忽略
  // Range 时立即中止，不能为了显示格式偷偷下载整本书。
  Future<OpdsFile?> _identify(Uri url) async {
    final result = await client.get(url, range: 'bytes=0-255');
    final res = result.response;
    final headers = res.headers;
    final type = headers.value('content-type') ?? '';
    final disposition = headers.value('content-disposition') ?? '';
    final name =
        RegExp(
          r'''filename\*?\s*=\s*(?:UTF-8'')?"?([^";]+)''',
          caseSensitive: false,
        ).firstMatch(disposition)?[1] ??
        '';
    var format = opdsFormat(type, result.url, name: name);
    final size = res.statusCode == 206
        ? int.tryParse((headers.value('content-range') ?? '').split('/').last)
        : res.contentLength;
    if (format == null && res.statusCode == 206) {
      final bytes = await OpdsClient.collect(res, 256);
      final text = latin1.decode(bytes);
      if (text.startsWith('%PDF-')) {
        format = BookFormat.pdf;
      } else if (text.startsWith('PK\u0003\u0004')) {
        format = text.contains('application/epub+zip')
            ? BookFormat.epub
            : BookFormat.zip;
      } else if (text.length >= 68 && text.substring(60, 68) == 'BOOKMOBI') {
        format = BookFormat.mobi;
      }
    } else {
      await OpdsClient.cancel(res);
    }
    return format == null
        ? null
        : OpdsFile(
            url: url,
            format: format,
            size: (size ?? 0) > 0 ? size : null,
          );
  }

  // 缩略图只在本次浏览内复用。限制字节和条数，不把含访问密钥的 URL
  // 写进磁盘图片缓存；同一图标出现在不同分组时共用一次请求。
  final _covers = <Uri, Uint8List>{};
  Uint8List? cachedImage(Uri? url) => _covers[url];
  Uint8List? cachedCover(OpdsBook book) =>
      _covers[book.cover] ?? _covers[book.thumbnail];
  final _loading = <Uri, Future<Uint8List>>{};
  final _queue =
      <Uri, ({Completer<Uint8List> result, List<bool Function()> wanted})>{};
  int _bytes = 0;
  bool _closed = false;
  Future<Uint8List> cover(Uri url, {bool Function()? wanted}) {
    final cached = _covers.remove(url);
    if (cached != null) {
      _covers[url] = cached;
      return Future.value(cached);
    }
    final active = _loading[url];
    if (active != null) return active;
    final pending = _queue.putIfAbsent(
      url,
      () => (result: Completer<Uint8List>(), wanted: []),
    );
    pending.wanted.add(wanted ?? () => true);
    _loadVisible();
    return pending.result.future;
  }

  // HttpClient 只限制同一站点的并发。这里还要跳过快速滚动后离屏的条目，
  // 同一张图有多个使用者时，只要其中一个还在视区内就继续取图。
  void _loadVisible() {
    while (_loading.length < 4 && _queue.isNotEmpty) {
      final url = _queue.keys.first;
      final pending = _queue.remove(url)!;
      if (_closed || !pending.wanted.any((visible) => visible())) {
        pending.result.completeError(const CloudError('已取消加载封面'));
        continue;
      }
      final active = _loading[url] = _cover(url).whenComplete(() {
        _loading.remove(url);
        _loadVisible();
      });
      pending.result.complete(active);
    }
  }

  Future<Uint8List> _cover(Uri url) async {
    if (_closed) throw const CloudError('书库连接已关闭');
    final data = await (_images ??= client.fork()).picture(url);
    if (!_closed && data.length <= 4 * 1024 * 1024) {
      _bytes += data.length;
      _covers[url] = data;
      while (_covers.length > 150 || _bytes > 12 * 1024 * 1024) {
        _bytes -= _covers.remove(_covers.keys.first)!.length;
      }
    }
    return data;
  }

  void close() {
    _closed = true;
    client.close();
    _images?.close();
    for (final item in _queue.values) {
      item.result.completeError(const CloudError('书库连接已关闭'));
    }
    _queue.clear();
    _covers.clear();
    _searches.clear();
  }
}

extension _BookDetails on OpdsBook {
  /// 详情常会省略列表里已有的链接。始终沿用原条目的身份，避免从两个入口打开
  /// 同一本书时因为详情使用 ISBN、列表使用 UUID 而各建一份阅读记录。
  OpdsBook withDetails(OpdsBook extra) {
    // 完整条目可能只给了某一版的新签名。按标题或稳定地址合并相同版本，
    // 不能因其中一版也是 EPUB 就丢掉列表里的另一版。
    bool replaced(OpdsFile old) {
      bool sameKind(OpdsFile next) =>
          next.format == old.format && next.streaming == old.streaming;
      final choices = extra.files.where(sameKind);
      if (choices.isEmpty) return false;
      if (choices.length == 1 &&
          files.where(sameKind).length == 1 &&
          (old.title.isEmpty || choices.first.title.isEmpty)) {
        return true;
      }
      final uniqueTitle =
          old.title.isNotEmpty &&
          files.where((f) => sameKind(f) && f.title == old.title).length == 1;
      return choices.any(
        (file) =>
            uniqueTitle && old.title == file.title ||
            stableUrl(old.url) == stableUrl(file.url),
      );
    }

    return OpdsBook(
      origin: origin,
      identifier: identifier,
      title: extra.title.isEmpty ? title : extra.title,
      author: extra.author.isEmpty ? author : extra.author,
      summary: extra.summary.isEmpty ? summary : extra.summary,
      language: extra.language.isEmpty ? language : extra.language,
      publisher: extra.publisher.isEmpty ? publisher : extra.publisher,
      published: extra.published.isEmpty ? published : extra.published,
      categories: extra.categories.isEmpty ? categories : extra.categories,
      thumbnail: extra.thumbnail ?? thumbnail,
      cover: extra.cover ?? cover,
      detail: detail,
      untyped: {...extra.untyped, ...untyped}.toList(),
      files: [
        ...extra.files,
        for (final file in files)
          if (!replaced(file)) file,
      ],
    );
  }
}
