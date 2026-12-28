import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../remote_file.dart';
import 'opds_auth.dart';
import 'opds_urls.dart';

class OpdsStatus extends CloudError {
  const OpdsStatus(this.code, super.message);
  final int code;
  @override
  bool get temporary => const {408, 429, 500, 502, 503, 504}.contains(code);
}

typedef OpdsResponse = ({Uri url, HttpClientResponse response});

/// 书目、封面、书籍共用重定向和认证规则。即使下载跳到另一个端口，
/// 也不能把书库密码跟着发过去。签名链接只来自服务端，绝不自行追加密钥。
class OpdsClient {
  OpdsClient(this.root, String username, String password, {HttpClient? client})
    : _auth = OpdsAuth(username, password),
      _http = client ?? HttpClient() {
    _http
      ..connectionTimeout = const Duration(seconds: 12)
      ..autoUncompress = false
      ..maxConnectionsPerHost = 4;
  }

  final Uri root;
  final OpdsAuth _auth;
  final HttpClient _http;
  OpdsClient fork() => OpdsClient(root, _auth.user, _auth.password);
  bool _closed = false;
  static const timeout = Duration(seconds: 30);
  // 有的书库第一次取漫画时会先解压整卷。只给这次取图额外的等待时间。
  static const firstPageTimeout = Duration(seconds: 240);
  static const feedTypes =
      'application/opds+json, application/atom+xml, application/opds-publication+json, '
      'application/opensearchdescription+xml, application/json, application/xml, */*;q=0.1';

  void close() {
    if (_closed) return;
    _closed = true;
    _http.close(force: true);
  }

  Future<OpdsResponse> get(
    Uri url, {
    String accept = '*/*',
    bool compressed = false,
    String? range,
    RemoteEntry? version,
    Duration responseTimeout = timeout,
  }) async {
    var challenged = false;
    for (var hop = 0; hop < 7; hop++) {
      if (_closed) throw const CloudError('书库连接已关闭');
      if (!webAddress(url) || root.scheme == 'https' && url.scheme != 'https') {
        throw const CloudError('书库返回了不安全的地址');
      }
      final request = await _http.getUrl(url).timeout(timeout);
      request.followRedirects = false;
      final headers = request.headers;
      headers.set('Accept', accept);
      headers.set('Accept-Encoding', compressed ? 'gzip' : 'identity');
      if (url.origin == root.origin) {
        final header = _auth.header(url);
        if (header != null) headers.set('Authorization', header);
      }
      if (range != null) headers.set('Range', range);
      if (version?.strongTag case final tag?) {
        headers.set('If-Match', tag);
      } else if (version?.modified case final modified?) {
        headers.set('If-Unmodified-Since', modified);
      }
      final res = await request.close().timeout(
        responseTimeout,
        onTimeout: () {
          request.abort();
          throw TimeoutException('OPDS');
        },
      );
      final code = res.statusCode;
      if (code == 200 || code == 206) return (url: url, response: res);
      await cancel(res);
      if (const {301, 302, 303, 307, 308}.contains(code)) {
        final target = opdsUrl(url, res.headers.value('location'));
        if (target == null) throw const CloudError('书库跳转地址无效或不安全');
        url = target;
        continue;
      }
      if (code == 401 &&
          !challenged &&
          url.origin == root.origin &&
          _auth.challenge(res.headers['www-authenticate'] ?? const [])) {
        challenged = true;
        continue;
      }
      if (code == 412 || code == 416 && version != null) throw changedFile;
      throw OpdsStatus(code, switch (code) {
        401 => '书库认证失败，请核对账号、密码或访问密钥',
        403 => '没有访问这项内容的权限',
        404 || 410 => '找不到书目或文件，请刷新书库',
        429 || 503 => '书库暂时繁忙，请稍后重试',
        _ => '书库访问失败（HTTP $code）',
      });
    }
    throw const CloudError('书库跳转次数过多，请检查地址');
  }

  static Future<void> cancel(HttpClientResponse res) =>
      res.listen(null).cancel();

  static Stream<List<int>> stream(
    HttpClientResponse res, {
    bool compressed = false,
    Duration idleTimeout = timeout,
  }) async* {
    final encoding = res.headers.value('content-encoding')?.toLowerCase();
    if (encoding == null || encoding == 'identity') {
      yield* res.timeout(idleTimeout);
    } else if (compressed && encoding == 'gzip') {
      yield* gzip.decoder.bind(res.timeout(timeout));
    } else {
      await cancel(res);
      throw const CloudError('服务器返回了不支持的压缩数据');
    }
  }

  static Future<Uint8List> collect(
    HttpClientResponse res,
    int limit, {
    bool compressed = false,
    Duration idleTimeout = timeout,
  }) async {
    if (res.contentLength > limit) {
      await cancel(res);
      throw const CloudError('书库返回的数据过大');
    }
    final out = BytesBuilder(copy: false);
    await for (final bytes in stream(
      res,
      compressed: compressed,
      idleTimeout: idleTimeout,
    )) {
      if (out.length + bytes.length > limit) {
        throw const CloudError('书库返回的数据过大');
      }
      out.add(bytes);
    }
    return out.takeBytes();
  }

  Future<({Uri url, Uint8List bytes})> document(Uri url) async {
    final result = await get(url, accept: feedTypes, compressed: true);
    if (result.response.statusCode != 200) {
      await cancel(result.response);
      throw const CloudError('书库没有返回完整目录');
    }
    final bytes = await collect(
      result.response,
      32 * 1024 * 1024,
      compressed: true,
    );
    return (url: result.url, bytes: bytes);
  }

  Future<Uint8List> picture(
    Uri url, {
    int limit = 12 * 1024 * 1024,
    bool opening = false,
  }) async {
    final wait = opening ? firstPageTimeout : timeout;
    final result = await get(url, accept: 'image/*', responseTimeout: wait);
    if (result.response.statusCode != 200) {
      await cancel(result.response);
      throw const CloudError('书库图片不完整');
    }
    return collect(result.response, limit, idleTimeout: wait);
  }
}
