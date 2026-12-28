import '../remote_file.dart';

Uri opdsRoot(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null || !webAddress(uri) || uri.hasFragment) {
    throw const CloudError('请输入有效的 OPDS 地址');
  }
  // 不擅自补斜线、去掉查询串或拆分路径。三者都会影响服务器对密钥及相对路径的解释。
  return uri;
}

bool webAddress(Uri url) =>
    (url.scheme == 'https' || url.scheme == 'http') &&
    url.host.isNotEmpty &&
    url.userInfo.isEmpty;

Uri? opdsUrl(Uri base, String? href) {
  if (href == null || href.trim().isEmpty) return null;
  try {
    final result = base.resolve(href.trim()).removeFragment();
    if (!webAddress(result) ||
        (base.scheme == 'https' && result.scheme != 'https')) {
      return null;
    }
    return result;
  } on FormatException {
    return null;
  }
}

String templateText(String text) => text
    .replaceAll(RegExp('%7b', caseSensitive: false), '{')
    .replaceAll(RegExp('%7d', caseSensitive: false), '}');

/// 重新授权后只替换属于旧书库的路径前缀以及原本已携带的同名参数。
/// 不把密钥复制到其他站点或原本不需要凭据的链接。
Uri moveOpdsUrl(Uri link, Uri before, Uri after) {
  if (link == before) return after;
  if (link.origin != before.origin || before.origin != after.origin) {
    return link;
  }
  final old = before.path.endsWith('/') ? before.path : '${before.path}/';
  final next = after.path.endsWith('/') ? after.path : '${after.path}/';
  var result = link;
  if (before.path != after.path) {
    if (link.path == before.path) {
      result = link.replace(path: after.path);
    } else if (link.path.startsWith(old)) {
      result = link.replace(path: next + link.path.substring(old.length));
    }
  }
  if (before.hasQuery && result.hasQuery) {
    final parameters = {...result.queryParametersAll};
    for (final entry in before.queryParameters.entries) {
      if (result.queryParameters[entry.key] != entry.value) continue;
      parameters.remove(entry.key);
      if (after.queryParametersAll[entry.key] case final values?) {
        parameters[entry.key] = values;
      }
    }
    result = result.replace(queryParameters: parameters);
  }
  return result;
}

/// 对同一个书目忽略常见的临时签名字段，保留区分书籍和版本的业务参数。
/// 只用于取摘要。实际 HTTP 请求必须使用服务器原链接。
String stableUrl(Uri url) {
  final args = url.queryParametersAll;
  final keys = args.keys.where((key) {
    final lower = key.toLowerCase();
    return !const {
          'token',
          'access_token',
          'auth',
          'key',
          'apikey',
          'api_key',
          'authkey',
          'signature',
          'sig',
          'expires',
          'expire',
          'timestamp',
        }.contains(lower) &&
        !lower.startsWith('x-amz-') &&
        !lower.startsWith('x-goog-');
  }).toList()..sort();
  return url
      .replace(queryParameters: {for (final k in keys) k: args[k]!})
      .removeFragment()
      .toString();
}
