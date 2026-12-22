import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/models/app_release.dart';

final firstReleasePage = Uri.https(
  'api.github.com',
  '/repos/lolipop54/TaleTin/releases',
  {'per_page': '100', 'page': '1'},
);
const _timeout = Duration(seconds: 20);

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

bool trustedImage(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    ((uri.host == 'github.com' && uri.path.startsWith('/user-attachments/')) ||
        const {
          'user-images.githubusercontent.com',
          'private-user-images.githubusercontent.com',
          'raw.githubusercontent.com',
          'github-production-user-asset-6210df.s3.amazonaws.com',
        }.contains(uri.host));

/// 每次下载有自己的连接，取消下载不影响正在查阅的日志图片。
class GithubConnection {
  final _client = HttpClient()
    ..connectionTimeout = _timeout
    ..userAgent = 'TaleTin';
  void close() => _client.close(force: true);

  Future<HttpClientResponse> get(Uri uri, {String? etag, String? token}) async {
    for (var i = 0; i < 6; i++) {
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !(trustedImage(uri) ||
              const {
                'api.github.com',
                'github.com',
                'release-assets.githubusercontent.com',
                'objects.githubusercontent.com',
                'github-releases.githubusercontent.com',
              }.contains(uri.host))) {
        throw const UpdateFailure('无法确认文件来源');
      }
      final request = await _client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      if (uri.host == 'api.github.com') {
        request.headers.set('Accept', 'application/vnd.github+json');
        if (etag != null) request.headers.set('If-None-Match', etag);
        if (token != null) {
          request.headers.set('Authorization', 'Bearer $token');
        }
      }
      final response = await request.close().timeout(_timeout);
      if (!response.isRedirect) return response;
      uri = uri.resolve(response.headers.value('location')!);
      await response.drain<void>().timeout(_timeout);
    }
    throw const UpdateFailure('重定向次数过多');
  }

  Future<Uint8List> bytes(Uri uri, int limit) async {
    final response = await get(uri);
    if (response.statusCode != 200) {
      throw HttpException('GitHub HTTP ${response.statusCode}');
    }
    return collectBytes(response, limit);
  }
}

Future<Uint8List> collectBytes(Stream<List<int>> stream, int limit) async {
  final data = BytesBuilder(copy: false);
  await for (final chunk in stream.timeout(_timeout)) {
    if (data.length + chunk.length > limit) throw const FormatException('响应过大');
    data.add(chunk);
  }
  return data.takeBytes();
}

class ReleasePage {
  ReleasePage(this.url, this.items, {this.etag, this.next});
  final Uri url;
  final List<AppRelease> items;
  final String? etag;
  final Uri? next;

  factory ReleasePage.fromJson(Map<String, dynamic> json) => ReleasePage(
    Uri.parse(json['url']),
    [for (final r in json['items']) AppRelease.fromJson(r)],
    etag: json['etag'],
    next: json['next'] == null ? null : Uri.parse(json['next']),
  );
  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'items': items,
    'etag': etag,
    'next': next?.toString(),
  };
}

class ReleaseHistory {
  ReleaseHistory(this.pages);
  final List<ReleasePage> pages;
  late final List<AppRelease> items = ({
    for (final p in pages)
      for (final item in p.items) item.id: item,
  }.values.toList()..sort((a, b) => b.published.compareTo(a.published)));
}

/// 临时离线说明使用负 ID，GitHub 的发布 ID 为正。仅保留还未正式发布的说明，
/// 不把已从 GitHub 撤下的普通历史版本重新并回列表。
List<AppRelease> includeOfflineNotes(
  List<AppRelease> published,
  Iterable<AppRelease> snapshot,
) {
  final pending = snapshot.where(
    (note) =>
        note.id < 0 &&
        note.number != null &&
        !published.any((item) => item.number?.compareTo(note.number!) == 0),
  );
  if (pending.isEmpty) return published;
  return [...pending, ...published]
    ..sort((a, b) => b.published.compareTo(a.published));
}

typedef PageReader = Future<ReleasePage> Function(Uri uri, ReleasePage? cached);

/// 未变更的第一页不能代表后面的页面。只在走完整条分页链以后交给调用方保存。
Future<ReleaseHistory> fetchHistory(
  PageReader read, [
  ReleaseHistory? previous,
]) async {
  final prior = {
    for (final page in previous?.pages ?? <ReleasePage>[]) page.url: page,
  };
  final pages = <ReleasePage>[];
  final visited = <Uri>{};
  Uri? uri = firstReleasePage;
  while (uri != null) {
    if (!visited.add(uri) || !validReleasePage(uri)) {
      throw const FormatException('分页链接无效');
    }
    final page = await read(uri, prior[uri]);
    pages.add(page);
    uri = page.next;
  }
  return ReleaseHistory(pages);
}

// GitHub 的下一页有时返回 /repositories/<id>/releases 而非仓库名。
bool validReleasePage(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'api.github.com' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    (uri.path.toLowerCase() == firstReleasePage.path.toLowerCase() ||
        RegExp(r'^/repositories/\d+/releases$').hasMatch(uri.path));

class GithubReleases {
  DateTime? retryAt;

  Future<ReleasePage> read(
    Uri uri,
    ReleasePage? cached, {
    String? token,
  }) async {
    if (retryAt?.isAfter(DateTime.now()) ?? false) {
      throw const UpdateFailure('GitHub 请求频繁，请稍后重试');
    }
    final connection = GithubConnection();
    try {
      final response = await connection.get(
        uri,
        etag: cached?.etag,
        token: token,
      );
      final headers = response.headers;
      if (response.statusCode == 304 && cached != null && cached.etag != null) {
        return cached;
      }
      if (response.statusCode == 429 || response.statusCode == 403) {
        final seconds = int.tryParse(headers.value('retry-after') ?? '');
        final reset = int.tryParse(headers.value('x-ratelimit-reset') ?? '');
        retryAt = seconds == null && reset != null
            ? DateTime.fromMillisecondsSinceEpoch(reset * 1000)
            : DateTime.now().add(Duration(seconds: seconds ?? 60));
        throw const UpdateFailure('GitHub 请求频繁，请稍后重试');
      }
      if (response.statusCode != 200) {
        throw HttpException('GitHub HTTP ${response.statusCode}');
      }
      final list = jsonDecode(
        utf8.decode(await collectBytes(response, 16 * 1024 * 1024)),
      ) as List;
      final links = headers['link']?.join(',') ?? '';
      final next = RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(links)?[1];
      if (next == null && links.contains('next')) {
        throw const FormatException('分页信息不完整');
      }
      final items = <AppRelease>[];
      for (final record in list) {
        if (record['prerelease'] as bool) continue;
        if (record['draft'] as bool) continue;
        if (!record.containsKey('body') || record['assets'] is! List) {
          throw const FormatException('发布信息不完整');
        }
        items.add(AppRelease.fromJson(record));
      }
      return ReleasePage(
        uri,
        items,
        etag: headers.value('etag'),
        next: next == null ? null : Uri.parse(next),
      );
    } finally {
      connection.close();
    }
  }
}

Future<void> saveAtomically(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final partial = File('${file.path}.part');
  try {
    await partial.writeAsBytes(bytes, flush: true);
    await partial.rename(file.path);
  } finally {
    if (await partial.exists()) await partial.delete();
  }
}
