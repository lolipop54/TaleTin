import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

String pictureCacheDir(String root, String id, int version) =>
    p.join(root, 'remote-pictures', id, '$version');

/// 正文只存这个本地资源名。原始查询参数留在书的图片清单，不进入文件名和日志。
abstract final class RemotePicture {
  static const prefix = 'remote-pictures/';
  static final _host = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  );
  static final _key = RegExp(r'^remote-pictures/[0-9a-f]{64}$');

  static bool isResource(String path) =>
      path.startsWith(prefix) && _key.hasMatch(path);
  static Uri? address(String raw) {
    if (raw.length < 8 ||
        raw.length > 8192 ||
        !(raw.startsWith('https://') ||
            raw.substring(0, 8).toLowerCase() == 'https://')) {
      return null;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        uri.host.length > 253 ||
        !_host.hasMatch(uri.host) ||
        uri.host.endsWith('.localhost') ||
        uri.host.endsWith('.local') ||
        (uri.hasPort && uri.port != 443)) {
      return null;
    }
    return uri.removeFragment();
  }

  static String resource(Uri uri) =>
      '$prefix${sha256.convert(utf8.encode(uri.toString()))}';
}
