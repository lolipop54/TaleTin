import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:taletin/data/services/github_releases.dart';
import 'package:taletin/data/services/release_notes.dart';
import 'package:taletin/domain/models/app_release.dart';

/// 只打包历史图文。网络失败时保留上次完整快照，不携带 API 凭据或过时下载地址。
Future<void> main(List<String> args) async {
  final snapshot = File('assets/releases/history.json');
  final draftId = Platform.environment['GT_RELEASE_DRAFT_ID'];
  final version = Platform.environment['GT_RELEASE_VERSION'] ?? '';
  final local = RegExp(
    r'^version:\s*([0-9.]+)',
    multiLine: true,
  ).firstMatch(await File('pubspec.yaml').readAsString())![1]!;
  if (version.isNotEmpty && ReleaseVersion.parse(version)?.base != local) {
    throw ArgumentError('GT_RELEASE_VERSION 必须与 pubspec.yaml 中的 $local 一致');
  }
  try {
    final history = await fetchHistory(GithubReleases().read);
    var records = [...history.items];
    if (records.isEmpty) throw const FormatException('没有正式发布记录');
    if (draftId != null) {
      final token = Platform.environment['GITHUB_TOKEN'];
      if (token == null || version.isEmpty) {
        throw ArgumentError('读取指定草稿需要 GITHUB_TOKEN 和 GT_RELEASE_VERSION');
      }
      final client = GithubConnection();
      try {
        final response = await client.get(
          firstReleasePage.replace(
            path: '${firstReleasePage.path}/${int.parse(draftId)}',
            query: '',
          ),
          token: token,
        );
        if (response.statusCode != 200) {
          throw HttpException('读取草稿失败 ${response.statusCode}');
        }
        final json = jsonDecode(
          utf8.decode(await collectBytes(response, 4 * 1024 * 1024)),
        );
        if (json['draft'] != true ||
            json['prerelease'] != false ||
            ReleaseVersion.parse(json['tag_name'], json['name']).toString() !=
                ReleaseVersion.parse(version).toString()) {
          throw const FormatException('草稿与待发版本不一致');
        }
        json['published_at'] = json['created_at'];
        records.insert(0, AppRelease.fromJson(json));
      } finally {
        client.close();
      }
    }
    if (await snapshot.exists()) {
      final previous = jsonDecode(await snapshot.readAsString());
      records = includeOfflineNotes(records, [
        for (final item in previous['items'])
          if ((item['id'] as int) < 0) AppRelease.fromJson(item),
      ]);
    }
    final images = <String, String>{};
    final existing = <String, String>{
      for (final file in Directory(
        'assets/changelog_images',
      ).listSync().whereType<File>())
        sha256.convert(await file.readAsBytes()).toString(): file.path
            .replaceAll('\\', '/'),
    };
    for (final uri
        in records.expand((r) => ReleaseNotes(r.body).images).toSet()) {
      final client = GithubConnection();
      try {
        final bytes = await client.bytes(uri, 10 * 1024 * 1024);
        final hash = sha256.convert(bytes).toString();
        final path = existing[hash] ?? 'assets/releases/$hash.img';
        if (!await File(path).exists()) await saveAtomically(File(path), bytes);
        images[uri.toString()] = path;
      } finally {
        client.close();
      }
    }
    final data = {
      if (draftId != null) 'containsDraft': true,
      'items': [for (final r in records) r.toJson()..remove('assets')],
      'images': images,
    };
    await saveAtomically(
      snapshot,
      utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
    );
    for (final f in snapshot.parent.listSync().whereType<File>()) {
      final path = f.path.replaceAll('\\', '/');
      if (RegExp(r'^assets/releases/[a-f0-9]{64}\.img$').hasMatch(path) &&
          !images.containsValue(path)) {
        await f.delete();
      }
    }
    stdout.writeln(
      '已同步 ${history.items.length} 条正式发布记录，离线快照含 ${records.length} 条说明、${images.length} 张配图',
    );
  } catch (e) {
    if (draftId != null ||
        args.contains('--strict') ||
        !await snapshot.exists()) {
      rethrow;
    }
    final cached = jsonDecode(await snapshot.readAsString());
    if (cached['containsDraft'] == true || (cached['items'] as List).isEmpty) {
      rethrow;
    }
    stderr.writeln('同步失败，沿用上一次完整的离线日志。$e');
  }
}
