import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/app_release.dart';
import 'github_releases.dart';

/// 整份分页记录优先。随包快照补充尚未发布的说明，不改变服务器分页或 ETag。
class UpdateStore {
  UpdateStore(String cacheRoot, {PageReader? read})
    : root = Directory(p.join(cacheRoot, 'updates')),
      read = read ?? GithubReleases().read;
  final Directory root;
  final PageReader read;
  Directory get packages => Directory(p.join(root.path, 'packages'));
  File get _file => File(p.join(root.path, 'history.json'));
  final images = <String, String>{};
  List<AppRelease> bundled = const [];
  ReleaseHistory? history;
  String? synced;
  List<AppRelease>? _visible;
  List<AppRelease> get items => _visible ?? bundled;

  Future<void> load(Future<String> Function(String) loadAsset) async {
    try {
      final data = jsonDecode(await loadAsset('assets/releases/history.json'));
      images.addAll(Map<String, String>.from(data['images']));
      bundled = [for (final r in data['items']) AppRelease.fromJson(r)];
    } catch (_) {
      // 快照缺失或损坏时仍可读缓存，随后按正常流程联网同步。
      bundled = const [];
    }
    try {
      final json = jsonDecode(await _file.readAsString());
      final pages = [
        for (final page in json['pages']) ReleasePage.fromJson(page),
      ];
      if (pages.isEmpty ||
          pages.first.url != firstReleasePage ||
          pages.last.next != null) {
        return;
      }
      for (var i = 1; i < pages.length; i++) {
        if (pages[i - 1].next != pages[i].url ||
            !validReleasePage(pages[i].url)) {
          return;
        }
      }
      synced = json['synced'] as String;
      history = ReleaseHistory(pages);
      // 旧缓存没有这个字段。新缓存只延续上次同步后仍待发布的说明。
      final pending = json['pendingNotes'] as List?;
      _visible = includeOfflineNotes(
        history!.items,
        bundled.where((note) => pending == null || pending.contains(note.tag)),
      );
    } catch (_) {
      /* 首次进入或系统回收过缓存，等待本次同步。 */
    }
  }

  Future<void> refresh(String installation) async {
    final response = await fetchHistory(read, history);
    final visible = includeOfflineNotes(response.items, items);
    await saveAtomically(
      _file,
      utf8.encode(
        jsonEncode({
          'synced': installation,
          'pages': response.pages,
          'pendingNotes': [
            for (final note in visible)
              if (note.id < 0) note.tag,
          ],
        }),
      ),
    );
    history = response;
    _visible = visible;
    synced = installation;
  }

  final _loading = <Uri, Future<Uint8List>>{};
  Future<Uint8List> image(Uri uri) => _loading.putIfAbsent(
    uri,
    () => _loadImage(uri).whenComplete(() => _loading.remove(uri)),
  );

  Future<Uint8List> _loadImage(Uri uri) async {
    if (!trustedImage(uri)) throw const FormatException('非 GitHub 图片');
    final file = File(
      p.join(
        root.path,
        'images',
        sha256.convert(utf8.encode(uri.toString())).toString(),
      ),
    );
    if (await file.exists()) return file.readAsBytes();
    final connection = GithubConnection();
    try {
      final bytes = await connection.bytes(uri, 10 * 1024 * 1024);
      await saveAtomically(file, bytes);
      return bytes;
    } finally {
      connection.close();
    }
  }

  Future<void> clear() async {
    if (_loading.isNotEmpty) {
      await Future.wait(
        _loading.values.map(
          (task) => task.then<void>((_) {}, onError: (Object _) {}),
        ),
      );
    }
    if (await root.exists()) await root.delete(recursive: true);
    history = null;
    _visible = null;
    synced = null;
  }
}
