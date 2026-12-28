import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../core/diagnostics/cloud_opening_trace.dart';
import '../../domain/services/publication_file.dart';

import 'remote_file.dart';

export 'remote_file.dart';

part 'dav_requests.dart';

// 原有目录与测试继续使用这个名字。读书与下载只依赖共用的文件信息。
typedef DavEntry = RemoteEntry;

bool _unsafe(String s) =>
    s == '..' ||
    s == '.' ||
    s.contains('/') ||
    s.contains('\\') ||
    s.contains('\x00');
Uri davRoot(String input) {
  final u = Uri.tryParse(input.trim());
  if (u == null ||
      u.host.isEmpty ||
      u.userInfo.isNotEmpty ||
      u.hasQuery ||
      u.hasFragment ||
      !['https', 'http'].contains(u.scheme) ||
      u.pathSegments.any(_unsafe)) {
    throw const CloudError('请输入有效的 WebDAV 地址');
  }
  return u.replace(
    pathSegments: [...u.pathSegments.where((e) => e.isNotEmpty), ''],
  );
}

class DavClient implements RemoteClient {
  DavClient(
    String url,
    String username,
    String password, {
    HttpClient? client,
    DavRequests? requests,
    this.embedded = false,
  }) : _requests = requests ?? DavRequests(),
       root = davRoot(url),
       _auth = username.isEmpty && password.isEmpty
           ? null
           : 'Basic ${base64Encode(utf8.encode('$username:$password'))}',
       _client = client ?? HttpClient() {
    _client
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false
      ..maxConnectionsPerHost = 4;
  }
  final DavRequests _requests;
  bool _closed = false;
  final Uri root;
  final bool embedded;
  final HttpClient _client;
  final String? _auth;
  static const _wait = Duration(seconds: 35);
  HttpClient? _previews;
  @override
  void close() {
    _closed = true;
    _requests._cancel(this);
    _previews?.close(force: true);
    _client.close(force: true);
  }

  // 预览只发给本机 OpenList。与原图分开排队，授权和临时链接都留在驱动里。
  @override
  Future<Uint8List?> preview(DavEntry file) async {
    if (!embedded) return null;
    final http = _previews ??= HttpClient()..maxConnectionsPerHost = 3;
    final req = await http.getUrl(address(file.path));
    req.followRedirects = false;
    if (_auth != null) req.headers.set('Authorization', _auth);
    req.headers.set('X-TaleTin-Preview', '1');
    if (file.strongTag case final tag?) req.headers.set('If-Match', tag);
    final res = await req.close().timeout(const Duration(seconds: 5));
    if (res.statusCode != 200 ||
        (file.strongTag != null &&
            res.headers.value('etag') != file.strongTag)) {
      await res.listen(null).cancel();
      CloudOpeningTrace.mark('preview-miss', res.statusCode);
      return null;
    }
    return _collect(res, 2 * 1024 * 1024);
  }

  Uri address(String path, {bool directory = false}) {
    final parts = path.split('/').where((e) => e.isNotEmpty);
    if (parts.any(_unsafe)) throw const CloudError('文件路径无效');
    return root.replace(
      pathSegments: [
        ...root.pathSegments.where((e) => e.isNotEmpty),
        ...parts,
        if (directory || parts.isEmpty) '',
      ],
    );
  }

  Future<HttpClientResponse> _request(
    Uri uri, {
    bool list = false,
    bool single = false,
    String? range,
    DavEntry? file,
  }) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final req = await _client
          .openUrl(list ? 'PROPFIND' : 'GET', uri)
          .timeout(_wait);
      req.followRedirects = false;
      final headers = req.headers;
      headers.set('Accept-Encoding', 'identity');
      if (_auth != null) headers.set('Authorization', _auth);
      if (range != null) headers.set('Range', range);
      if (file?.strongTag != null) {
        headers.set('If-Match', file!.strongTag!);
      } else if (file?.modified != null) {
        headers.set('If-Unmodified-Since', file!.modified!);
      }
      if (list) {
        headers.set('Depth', single ? '0' : '1');
        headers.contentType = ContentType(
          'application',
          'xml',
          charset: 'utf-8',
        );
        req.write(
          '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getetag/><d:getlastmodified/></d:prop></d:propfind>',
        );
      }
      final trace = CloudOpeningTrace.enabled && embedded;
      final start = trace ? CloudOpeningTrace.elapsed : 0;
      final id = trace ? CloudOpeningTrace.attempt : 0;
      final res = await req.close().timeout(_wait);
      if (trace) {
        CloudOpeningTrace.drive(
          id,
          start,
          list ? (single ? 0 : 1) : (range == null ? 2 : 3),
          res.headers.value('x-taletin-ms'),
        );
      }
      final code = res.statusCode;
      if (list ? code == 207 : code == 200 || code == 206) {
        final tag = res.headers.value('etag');
        if (file?.strongTag != null && tag != null && tag != file!.strongTag) {
          await res.listen(null).cancel();
          throw changedFile;
        }
        return res;
      }
      await res.listen(null).cancel();
      if ([301, 302, 307, 308].contains(code)) {
        final dest = uri.resolve(res.headers.value('location') ?? '');
        // WebDAV 凭据不能带到另一个主机或根目录以外。
        if (dest.userInfo.isEmpty &&
            dest.origin == root.origin &&
            dest.path.startsWith(root.path)) {
          uri = dest;
          continue;
        }
        throw const CloudError('服务器跳转到了其他地址，请核对 WebDAV 根目录');
      }
      if (code == 401 || code == 403) {
        throw const CloudError('授权失效或没有访问权限，请检查账号');
      }
      if (code == 412 || code == 416) throw changedFile;
      // 内置代理拒绝把网盘返回的整图伪装成分段。单独的图片仍能按原方式读取。
      if (embedded && range != null && file?.image == true && code == 500) {
        throw const NoRange();
      }
      if (single && (code == 405 || code == 501)) {
        throw const _UnsupportedStat();
      }
      if (const {429, 502, 503, 504}.contains(code)) {
        throw DavUnavailable(
          code,
          _retryAfter(res.headers.value('retry-after')),
        );
      }
      if (code == 404) throw const CloudError('没有找到该文件或目录');
      throw CloudError('网盘请求失败（HTTP $code）');
    }
    throw const CloudError('WebDAV 重定向次数过多');
  }

  /// 重开书架条目只要当前文件的版本，不在大目录里重新传输和排序所有文件。
  @override
  Future<DavEntry> stat(String path, {String? expected}) =>
      _requests.stat(this, path, expected);
  Future<DavEntry> _stat(String path) async {
    final parent = p.posix.dirname(path);
    final dir = address(parent, directory: true);
    DavEntry? find(List<DavEntry> files) =>
        files.where((e) => !e.directory && e.path == path).firstOrNull;
    try {
      final bytes = await _requests.run(this, () async {
        final res = await _request(address(path), list: true, single: true);
        return _collect(res, 1024 * 1024);
      });
      final file = find(parseDav(dir, parent, bytes));
      if (file?.size != null) return file!;
    } on _UnsupportedStat {
      // 部分 WebDAV 实现只允许对目录执行 PROPFIND。
    }
    return find(await list(parent)) ??
        (throw const CloudError('网盘文件已移动或删除，请重新选择'));
  }

  @override
  Future<List<DavEntry>> list(String path) async {
    final uri = address(path, directory: true);
    final data = await _requests.run(this, () async {
      final res = await _request(uri, list: true);
      return _collect(res, 32 * 1024 * 1024);
    });
    return data.length < 65536
        ? parseDav(uri, path, data)
        : _parseAsync(uri, path, data);
  }

  static Future<List<DavEntry>> _parseAsync(
    Uri uri,
    String path,
    Uint8List bytes,
  ) => Isolate.run(() => parseDav(uri, path, bytes));

  @override
  Future<Uint8List> read(
    DavEntry file,
    int start,
    int length, {
    void Function()? onHeaders,
    bool resumeSlow = true,
  }) => _requests.run(
    this,
    () => _read(file, start, length, onHeaders, resumeSlow),
  );
  Future<Uint8List> _read(
    DavEntry file,
    int start,
    int length,
    void Function()? onHeaders,
    bool resumeSlow,
  ) async {
    if (start < 0 ||
        length <= 0 ||
        file.size == null ||
        start + length > file.size!) {
      throw changedFile;
    }
    final end = start + length - 1;
    CloudOpeningTrace.mark('range', start, length);
    final res = await _request(
      address(file.path),
      range: 'bytes=$start-$end',
      file: file,
    );
    if (res.statusCode != 206) {
      await res.listen(null).cancel();
      throw const NoRange();
    }
    CloudOpeningTrace.mark('headers', start);
    await _validate(res, file, start, end);
    onHeaders?.call();
    final data = resumeSlow && embedded && file.image && file.strongTag != null
        ? await _pictureBytes(res, file, start, length)
        : await _collect(res, length);
    CloudOpeningTrace.mark('received', start, data.length);
    if (data.length != length) throw changedFile;
    return data;
  }

  Future<void> _validate(
    HttpClientResponse res,
    DavEntry file,
    int start,
    int end,
  ) async {
    final tag = res.headers.value('etag');
    if (res.headers.value('content-range')?.toLowerCase() !=
            'bytes $start-$end/${file.size}' ||
        res.contentLength >= 0 && res.contentLength != end - start + 1 ||
        tag != null && file.strongTag != null && tag != file.strongTag) {
      await res.listen(null).cancel();
      throw changedFile;
    }
  }

  // 偶尔只有一张图的连接很慢，邻页已下载完它还没到。保留已收到的前缀，
  // 取消慢流后只补剩余区间一次。read 会再次核对版本和范围，续读不递归重试。
  Future<Uint8List> _pictureBytes(
    HttpClientResponse res,
    DavEntry file,
    int start,
    int length,
  ) async {
    const mib = 1024 * 1024;
    if (length < mib) return _collect(res, length);
    final clock = Stopwatch()..start();
    final data = BytesBuilder(copy: false);
    var resume = false;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 2))) {
        if (data.length + chunk.length > length) throw changedFile;
        data.add(chunk);
        final ms = clock.elapsedMilliseconds;
        if (ms >= 2000 &&
            length - data.length >= mib &&
            data.length * 1000 < ms * mib) {
          resume = true;
          break;
        }
      }
    } on TimeoutException {
      resume = true;
    }
    if (resume && data.length < length) {
      final offset = start + data.length, missing = length - data.length;
      CloudOpeningTrace.mark('resume', offset, missing);
      data.add(await read(file, offset, missing, resumeSlow: false));
    }
    return data.takeBytes();
  }

  @override
  Future<Uint8List> image(
    DavEntry file, {
    bool first = false,
    void Function()? onHeaders,
  }) async {
    const limit = 50 * 1024 * 1024;
    final length = file.size ?? 0;
    if (length > limit) throw const CloudError('图片过大');
    // 首图最影响打开体验。三段共用同一条百度链接，留一路给下一张。
    // 只拼接有强版本号的原图，各段都核对范围、长度和版本。
    if (embedded && file.strongTag != null && length >= 1024 * 1024) {
      try {
        if (!first || length < 3 * 1024 * 1024) {
          return await _wholeImage(file, onHeaders, resumeSlow: true);
        }
        final part = length ~/ 3;
        final chunks = await Future.wait([
          read(file, 0, part, onHeaders: onHeaders),
          read(file, part, part),
          read(file, part * 2, length - part * 2),
        ]);
        final bytes = Uint8List(length);
        for (var i = 0; i < chunks.length; i++) {
          bytes.setAll(i * part, chunks[i]);
        }
        return bytes;
      } on NoRange {
        // 只有整图读取可用时不再尝试切段。
      }
    }
    return _wholeImage(file, onHeaders);
  }

  Future<Uint8List> _wholeImage(
    DavEntry file,
    void Function()? onHeaders, {
    bool resumeSlow = false,
  }) => _requests.run(this, () => _receiveImage(file, onHeaders, resumeSlow));
  Future<Uint8List> _receiveImage(
    DavEntry file,
    void Function()? onHeaders,
    bool resumeSlow,
  ) async {
    final res = await _request(address(file.path), file: file);
    CloudOpeningTrace.mark('image-headers', file.size);
    if (res.statusCode == 200) onHeaders?.call();
    final data = resumeSlow && res.statusCode == 200
        ? await _pictureBytes(res, file, 0, file.size!)
        : await _collect(res, 50 * 1024 * 1024);
    if (res.statusCode != 200 ||
        file.size != null && file.size != data.length) {
      throw changedFile;
    }
    return data;
  }

  /// 仅接续同一版本。服务器忽略 Range 时从头覆盖，避免重复拼接已有内容。
  @override
  Future<void> download(
    DavEntry file,
    File part,
    int limit,
    void Function(int) progress, {
    void Function(int)? onSize,
  }) =>
      _requests.run(this, () => _download(file, part, limit, progress, onSize));
  Future<void> _download(
    DavEntry file,
    File part,
    int limit,
    void Function(int) progress,
    void Function(int)? onSize,
  ) async {
    if ((file.size ?? 0) > limit) throw const CloudError('超过书籍大小上限');
    await part.parent.create(recursive: true);
    var start = 0;
    if (file.version != null && file.size != null && await part.exists()) {
      start = await part.length();
      if (start >= file.size!) start = 0;
    }
    final res = await _request(
      address(file.path),
      range: start == 0 ? null : 'bytes=$start-',
      file: file,
    );
    if (res.statusCode == 206 && start > 0) {
      await _validate(res, file, start, file.size! - 1);
    } else if (res.statusCode == 200) {
      start = 0;
    } else {
      await res.listen(null).cancel();
      throw changedFile;
    }
    final total =
        file.size ?? (res.contentLength < 0 ? null : start + res.contentLength);
    if ((total ?? 0) > limit ||
        res.contentLength >= 0 && start + res.contentLength != total) {
      await res.listen(null).cancel();
      throw changedFile;
    }
    final sink = part.openWrite(
      mode: start == 0 ? FileMode.write : FileMode.append,
    );
    var count = start;
    // 首次上报断点，不把已有字节算作本次网络传输。
    if (total != null) onSize?.call(total);
    progress(start);
    try {
      await sink.addStream(
        res.timeout(_wait).map((chunk) {
          count += chunk.length;
          if (count > limit || total != null && count > total) {
            throw changedFile;
          }
          progress(count);
          return chunk;
        }),
      );
    } finally {
      await sink.close();
    }
    if (count == 0 || total != null && count != total) {
      throw const CloudError('下载未完成，请重试');
    }
  }

  static Future<Uint8List> _collect(HttpClientResponse res, int limit) async {
    final data = BytesBuilder(copy: false);
    await for (final bytes in res.timeout(_wait)) {
      if (data.length + bytes.length > limit) {
        throw const CloudError('网盘返回的数据过大');
      }
      data.add(bytes);
    }
    return data.takeBytes();
  }
}

List<DavEntry> parseDav(Uri requested, String path, Uint8List bytes) {
  final xml = XmlDocument.parse(utf8.decode(bytes));
  if (xml.rootElement.name.local != 'multistatus') {
    throw const CloudError('无法解析 WebDAV 目录');
  }
  final result = <String, DavEntry>{};
  final base = requested.pathSegments.where((x) => x.isNotEmpty).toList();
  for (final row in xml.rootElement.childElements.where(
    (e) => e.name.local == 'response',
  )) {
    final href = row.getElement('href', namespace: '*')?.innerText;
    if (href == null || href.isEmpty) continue;
    final target = requested.resolve(href);
    final parts = target.pathSegments.where((e) => e.isNotEmpty).toList();
    if (target.origin != requested.origin ||
        parts.length != base.length + 1 ||
        _unsafe(parts.last)) {
      continue;
    }
    if (!base.asMap().entries.every(
      (entry) => parts[entry.key] == entry.value,
    )) {
      continue;
    }
    final props = <String, XmlElement>{};
    for (final stat in row.findElements('propstat', namespace: '*')) {
      if (!(stat
              .getElement('status', namespace: '*')
              ?.innerText
              .contains(' 200') ??
          false)) {
        continue;
      }
      for (final item
          in stat.getElement('prop', namespace: '*')?.childElements ??
              const <XmlElement>[]) {
        props[item.name.local] = item;
      }
    }
    if (props.isEmpty) continue;
    final key = p.posix.join(path, parts.last);
    result[key] = DavEntry(
      key,
      directory:
          props['resourcetype']?.childElements.any(
            (e) => e.name.local == 'collection',
          ) ??
          target.path.endsWith('/'),
      size: int.tryParse(props['getcontentlength']?.innerText.trim() ?? ''),
      etag: props['getetag']?.innerText.trim(),
      modified: props['getlastmodified']?.innerText.trim(),
    );
  }
  return result.values.toList()..sort(
    (a, b) => a.directory == b.directory
        ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
        : a.directory
        ? -1
        : 1,
  );
}
