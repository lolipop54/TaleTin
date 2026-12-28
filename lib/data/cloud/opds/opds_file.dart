import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../../domain/use_cases/import_books.dart';
import '../remote_file.dart';
import 'opds_client.dart';
import 'opds_page_stream.dart';
import 'opds_repository.dart';
import 'opds_source.dart';

/// 一个连接只服务用户选定的一种文件。书目给出的大小和时间不能当作文件版本，
/// 以最终 GET 响应为准。重开书架时从受保护的书目位置解析新地址。
class OpdsFileClient implements RemoteClient {
  OpdsFileClient(this.repo, this.source, {OpdsEntry? selected})
    : _current = selected;
  final OpdsRepository repo;
  final OpdsSource source;
  OpdsEntry? _current;
  Future<OpdsEntry>? _pending;
  OpdsPageStream? _pages;
  OpdsEntry? get current => _current;
  bool _firstReady = false;
  Future<Uint8List>? _opening;
  String? _openingPath;

  Future<OpdsEntry> _resolve() async {
    if (_current case final item?) return item;
    return _pending ??= source
        .resolve(repo)
        .then((entry) => _current = entry)
        .whenComplete(() {
          _pending = null;
        });
  }

  Future<OpdsEntry> _refresh(OpdsEntry old, OpdsStatus failure) async {
    if (!const {401, 403, 404, 410}.contains(failure.code)) throw failure;
    // 同时过期的分块公用一次更新。每个请求最多重试一次，长时间阅读中
    // 下一次过期仍可换新地址，不能把整个阅读会话限制为只能更新一次。
    if (_current == old) _current = null;
    return _resolve();
  }

  Future<HttpClientResponse> _request({
    String? range,
    RemoteEntry? version,
  }) async {
    final item = await _resolve();
    Future<HttpClientResponse> fetch(OpdsEntry selected) async {
      final result = await repo.client.get(
        selected.file.url,
        // 部分书库同一路径同时提供多种格式，由 Accept 决定实际返回的原件。
        accept: selected.file.mediaType.isEmpty
            ? '*/*'
            : '${selected.file.mediaType}, */*;q=0.1',
        range: range,
        version: version,
      );
      final response = result.response;
      final mime = response.headers
          .value('content-type')
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (const {
        'text/html',
        'application/xhtml+xml',
        'application/json',
        'application/atom+xml',
        'application/opds+json',
        'application/vnd.adobe.adept+xml',
        'application/vnd.readium.lcp.license.v1.0+json',
      }.contains(mime)) {
        await OpdsClient.cancel(response);
        throw const CloudError('书库返回了网页或授权文件，请核对登录状态和下载权限');
      }
      return response;
    }

    try {
      return await fetch(item);
    } on OpdsStatus catch (e) {
      final next = await _refresh(item, e);
      // 已在读书时，无法确认新地址的版本就不能把新旧分段拼接到一起。
      if (version != null &&
          version.strongTag == null &&
          version.modified == null) {
        throw changedFile;
      }
      return fetch(next);
    }
  }

  static final _range = RegExp(
    r'^bytes (\d+)-(\d+)/(\d+)$',
    caseSensitive: false,
  );

  static Future<void> _check(
    HttpClientResponse res,
    RemoteEntry expected, {
    int? first,
    int? last,
  }) async {
    final headers = res.headers;
    final tag = headers.value('etag'),
        modified = headers.value('last-modified');
    final total = expected.size;
    final match = _range.firstMatch(headers.value('content-range') ?? '');
    if (expected.strongTag != null &&
            tag != null &&
            tag != expected.strongTag ||
        expected.strongTag == null &&
            expected.modified != null &&
            modified != null &&
            modified != expected.modified ||
        first != null &&
            (match == null ||
                int.tryParse(match[1]!) != first ||
                int.tryParse(match[2]!) != last ||
                int.tryParse(match[3]!) != total ||
                res.contentLength >= 0 &&
                    res.contentLength != last! - first + 1)) {
      await OpdsClient.cancel(res);
      throw changedFile;
    }
  }

  /// 列表选择时探测一次，重开、重试、断点续传前重新核对实际文件。
  /// 对忽略 Range 的 200 响应只读头部，下载仍由用户明确发起。
  Future<OpdsEntry> probe({bool download = false}) async {
    final requested = await _resolve();
    if (requested.directory) {
      if (download) throw const CloudError('逐页阅读不提供整本下载');
      return requested;
    }
    OpdsEntry unavailable(OpdsEntry item) {
      if (!download) throw const NoRange();
      // 响应的区间本身不可靠，完整下载不能沿用该响应头来续传。
      return OpdsEntry(
        item.bookInfo,
        item.file,
        checked: true,
        savedPath: item.path,
      );
    }

    final HttpClientResponse res;
    try {
      res = await _request(range: 'bytes=0-0');
    } on OpdsStatus catch (e) {
      if (!const {400, 405, 416, 501}.contains(e.code)) rethrow;
      return unavailable(requested);
    }
    final current = await _resolve();
    final match = _range.firstMatch(res.headers.value('content-range') ?? '');
    final partial = res.statusCode == 206;
    final size = partial ? int.tryParse(match?[3] ?? '') : res.contentLength;
    if (partial &&
        (size == null ||
            size <= 0 ||
            match?[1] != '0' ||
            match?[2] != '0' ||
            res.contentLength >= 0 && res.contentLength != 1)) {
      await OpdsClient.cancel(res);
      return unavailable(current);
    }
    if ((size ?? 0) > ImportBooksUseCase.maxSourceBytes) {
      await OpdsClient.cancel(res);
      throw const CloudError('超过 2 GiB');
    }
    final file = OpdsEntry(
      current.bookInfo,
      current.file,
      size: (size ?? 0) > 0 ? size : null,
      etag: res.headers.value('etag'),
      modified: res.headers.value('last-modified'),
      savedPath: current.path,
      checked: true,
    );
    if (!partial) {
      await OpdsClient.cancel(res);
      if (download) return file;
      throw const NoRange();
    }
    final data = await OpdsClient.collect(res, 1);
    if (data.length != 1) return unavailable(current);
    return file;
  }

  @override
  Future<RemoteEntry> stat(String path, {String? expected}) => probe();

  @override
  Future<Uint8List> read(RemoteEntry file, int start, int length) async {
    final end = start + length - 1;
    if (start < 0 || length <= 0 || file.size == null || end >= file.size!) {
      throw changedFile;
    }
    final res = await _request(range: 'bytes=$start-$end', version: file);
    if (res.statusCode != 206) {
      await OpdsClient.cancel(res);
      throw const NoRange();
    }
    await _check(res, file, first: start, last: end);
    final bytes = await OpdsClient.collect(res, length);
    if (bytes.length != length) throw changedFile;
    return bytes;
  }

  @override
  Future<void> download(
    RemoteEntry file,
    File part,
    int limit,
    void Function(int) progress, {
    void Function(int)? onSize,
  }) async {
    if (file.directory) throw const CloudError('逐页阅读不提供整本下载');
    await part.parent.create(recursive: true);
    var start = 0;
    if (file.strongTag != null && file.size != null && await part.exists()) {
      start = await part.length();
      if (start >= file.size!) start = 0;
    }
    final res = await _request(
      range: start == 0 ? null : 'bytes=$start-',
      version: file,
    );
    if (res.statusCode == 206) {
      if (start <= 0) {
        await OpdsClient.cancel(res);
        throw changedFile;
      }
      await _check(res, file, first: start, last: file.size! - 1);
    } else {
      start = 0;
      await _check(res, file);
    }
    final total =
        file.size ?? (res.contentLength < 0 ? null : start + res.contentLength);
    if ((total ?? 0) > limit ||
        res.contentLength >= 0 && total != start + res.contentLength) {
      await OpdsClient.cancel(res);
      if ((total ?? 0) > limit) throw const CloudError('超过 2 GiB');
      throw changedFile;
    }
    if (total != null) onSize?.call(total);
    var count = start;
    progress(count);
    final sink = part.openWrite(
      mode: start == 0 ? FileMode.write : FileMode.append,
    );
    try {
      await sink.addStream(
        OpdsClient.stream(res).map((bytes) {
          count += bytes.length;
          if (count > limit) throw const CloudError('超过 2 GiB');
          if (total != null && count > total) throw changedFile;
          progress(count);
          return bytes;
        }),
      );
    } finally {
      await sink.close();
    }
    if (count == 0 || total != null && count != total) throw changedFile;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final item = await _resolve();
    if (!item.directory || path != item.path) throw changedFile;
    return (_pages ??= OpdsPageStream(path, item.file)).entries;
  }

  @override
  Future<Uint8List> image(
    RemoteEntry file, {
    bool first = false,
    void Function()? onHeaders,
  }) async {
    // 恢复阅读的第一张不一定是第 1 页。等它完整返回后再放行邻页，
    // 避免书库尚在解压时，重复的取图请求再次触发整卷解压。
    if (!_firstReady) {
      final pending = _opening;
      if (pending != null) {
        if (_openingPath == file.path) return pending;
        await pending;
      } else {
        _openingPath = file.path;
        final job = _opening = _fetchImage(file, true).timeout(
          OpdsClient.firstPageTimeout,
          onTimeout: () {
            repo.cancelQueries();
            throw const CloudError('书库准备漫画超时，请重试');
          },
        );
        try {
          final bytes = await job;
          _firstReady = true;
          onHeaders?.call();
          return bytes;
        } finally {
          _opening = null;
        }
      }
    }
    final bytes = await _fetchImage(file, false);
    onHeaders?.call();
    return bytes;
  }

  Future<Uint8List> _fetchImage(RemoteEntry file, bool opening) async {
    final item = await _resolve();
    final pages = _pages;
    if (pages == null) throw changedFile;
    try {
      return await pages.image(repo.client, file, opening);
    } on OpdsStatus catch (e) {
      final next = await _refresh(item, e);
      if (next.file.pages != item.file.pages) throw changedFile;
      _pages = OpdsPageStream(next.path, next.file);
      return _pages!.image(repo.client, file, opening);
    }
  }

  @override
  Future<Uint8List?> preview(RemoteEntry file) async => null;

  @override
  void close() => repo.close();
}
