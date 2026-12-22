import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/app_release.dart';
import 'github_releases.dart';

class VerifiedPackage {
  const VerifiedPackage(this.asset, this.file, this.hash);
  final ReleaseAsset asset;
  final File file;
  final String hash;
  Future<bool> intact() async {
    if (!await file.exists() || await file.length() != asset.size) return false;
    // 在独立 isolate 流式复核落盘内容，百兆安装包不阻塞翻页与列表滚动。
    final path = file.path;
    return await Isolate.run(
          () async =>
              (await sha256.bind(File(path).openRead()).first).toString(),
        ) ==
        hash;
  }
}

String checksumFor(String manifest, String name) {
  final pattern = RegExp(
    r'^([0-9a-fA-F]{64})\s+\*?' + RegExp.escape(name) + r'$',
  );
  final hash = const LineSplitter()
      .convert(manifest)
      .map((line) => pattern.firstMatch(line.trim())?[1])
      .nonNulls
      .singleOrNull;
  if (hash == null) throw const UpdateFailure('无法确认安装包校验信息');
  return hash.toLowerCase();
}

class PackageDownload {
  final _connection = GithubConnection();
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    _connection.close();
  }

  Future<Stream<List<int>>> open(ReleaseAsset asset) async {
    final response = await _connection.get(asset.url);
    if (response.statusCode != 200 ||
        (response.contentLength >= 0 && response.contentLength != asset.size)) {
      throw const UpdateFailure('下载失败，请重新检查更新');
    }
    return response.timeout(const Duration(seconds: 30));
  }

  Future<String> expectedHash(AppRelease release, ReleaseAsset asset) async {
    if (asset.digest != null) return asset.digest!;
    final manifest = release.checksums;
    if (manifest == null) throw const UpdateFailure('缺少安装包校验信息');
    final data = await collectBytes(await open(manifest), 1024 * 1024);
    if (data.length != manifest.size ||
        manifest.digest != null &&
            sha256.convert(data).toString() != manifest.digest) {
      throw const UpdateFailure('校验清单不完整');
    }
    return checksumFor(utf8.decode(data), asset.name);
  }

  Future<VerifiedPackage?> run(
    Directory packages,
    AppRelease release,
    ReleaseAsset asset,
    void Function(double) progress,
  ) async {
    final partial = File(p.join(packages.path, 'download.part'));
    try {
      final hash = await expectedHash(release, asset);
      await packages.create(recursive: true);
      if (cancelled) return null;
      final destination = packageFile(packages, release, asset, hash);
      final cached = VerifiedPackage(asset, destination, hash);
      if (await cached.intact()) return cancelled ? null : cached;
      final stream = await open(asset);
      var written = 0;
      final timer = Stopwatch()..start();
      final sink = partial.openWrite();
      try {
        // addStream 遵从磁盘写入速度，避免快速网络把完整安装包堆进内存。
        await sink.addStream(
          stream.map((chunk) {
            written += chunk.length;
            if (cancelled || written > asset.size) {
              throw const UpdateFailure('安装包长度不符');
            }
            if (timer.elapsedMilliseconds >= 100) {
              progress(written / asset.size);
              timer.reset();
            }
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      if (cancelled) return null;
      if (written != asset.size ||
          !await VerifiedPackage(asset, partial, hash).intact()) {
        throw const UpdateFailure('安装包校验失败，请重新下载');
      }
      if (cancelled) return null;
      await partial.rename(destination.path);
      return cached;
    } catch (_) {
      if (cancelled) return null;
      rethrow;
    } finally {
      _connection.close();
      if (await partial.exists()) await partial.delete();
    }
  }
}

// 缓存键包含发布 ID、附件和校验信息。同名附件被替换时不能复用先前的包。
File packageFile(
  Directory packages,
  AppRelease release,
  ReleaseAsset asset,
  String hash,
) {
  final identity = [
    release.id,
    asset.toJson(),
    if (asset.digest == null) release.checksums?.toJson(),
  ];
  final key = sha256.convert(utf8.encode(jsonEncode(identity)));
  return File(
    p.join(packages.path, '$key-$hash${p.extension(asset.name).toLowerCase()}'),
  );
}

Future<VerifiedPackage?> restorePackage(
  Directory packages,
  AvailableUpdate? update,
) async {
  if (!await packages.exists()) return null;
  VerifiedPackage? result;
  await for (final file in packages.list(followLinks: false)) {
    if (file is! File) continue;
    final match = RegExp(r'^[a-f0-9]{64}-([a-f0-9]{64})\.(apk|exe|zip)$')
        .firstMatch(p.basename(file.path));
    if (match == null && p.basename(file.path) != 'download.part') continue;
    if (match != null && update != null && result == null) {
      for (final asset in update.packages) {
        final hash = asset.digest ?? match[1]!;
        if (packageFile(packages, update.release, asset, hash).path ==
                file.path &&
            await file.length() == asset.size) {
          // 实际导出或交给安装器前仍须重新读取文件、核对摘要。
          result = VerifiedPackage(asset, file, hash);
          break;
        }
      }
    }
    if (file.path != result?.file.path) await file.delete();
  }
  return result;
}
