import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 仅用于用户配置的书库源站。跨域跳转不共享 challenge、密码或请求头。
/// 有些 Calibre 实例只通过 Digest 提供书目，分段 GET 也要签实际路径与查询串。
class OpdsAuth {
  OpdsAuth(this.user, this.password);
  final String user, password;
  Map<String, String>? _digest;
  bool _basic = false;
  int _count = 0;
  String _cnonce = '';

  static final _start = RegExp(
    r'(?:^|,\s*)(Digest|Basic)\s+',
    caseSensitive: false,
  );
  static final _param = RegExp(
    r'([\w-]+)\s*=\s*(?:"((?:\\.|[^"\\])*)"|([^,\s]+))',
  );

  bool challenge(List<String> headers) {
    if (user.isEmpty && password.isEmpty) return false;
    final combined = headers.join(', ');
    final starts = _start.allMatches(combined).toList();
    var basic = false;
    Map<String, String>? best;
    for (var i = 0; i < starts.length; i++) {
      final match = starts[i];
      if (match[1]!.toLowerCase() == 'basic') {
        basic = true;
        continue;
      }
      final params = combined.substring(
        match.end,
        i + 1 < starts.length ? starts[i + 1].start : null,
      );
      final fields = <String, String>{
        for (final item in _param.allMatches(params))
          item[1]!.toLowerCase(): (item[2] ?? item[3]!).replaceAllMapped(
            RegExp(r'\\(.)'),
            (escaped) => escaped[1]!,
          ),
      };
      final algorithm = (fields['algorithm'] ?? 'MD5').toUpperCase();
      final qop = fields['qop']?.toLowerCase().split(',').map((s) => s.trim());
      if (fields['realm'] == null ||
          fields['nonce'] == null ||
          qop != null && !qop.contains('auth') ||
          !const {
            'MD5',
            'MD5-SESS',
            'SHA-256',
            'SHA-256-SESS',
          }.contains(algorithm)) {
        continue;
      }
      fields['algorithm'] = algorithm;
      if (best == null || algorithm.startsWith('SHA-256')) best = fields;
    }
    if (best == null && !basic) return false;
    _basic = best == null;
    if (best != null && _digest?['nonce'] != best['nonce']) {
      _count = 0;
      final random = Random.secure();
      _cnonce = base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
    }
    _digest = best;
    return true;
  }

  String? header(Uri uri) {
    if (_basic) return 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
    final info = _digest;
    if (info == null) return null;
    final algorithm = info['algorithm']!;
    final hash = algorithm.startsWith('SHA-256') ? sha256 : md5;
    String h(String text) => hash.convert(utf8.encode(text)).toString();
    String quote(String value) =>
        '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
    final realm = info['realm']!, nonce = info['nonce']!;
    final path = uri.path.isEmpty ? '/' : uri.path;
    final target = uri.hasQuery ? '$path?${uri.query}' : path;
    final nc = (++_count).toRadixString(16).padLeft(8, '0');
    final qop = info['qop'] != null;
    final session = algorithm.endsWith('-SESS');
    final userhash = info['userhash'] == 'true';
    final base = h('$user:$realm:$password');
    final ha1 = session ? h('$base:$nonce:$_cnonce') : base;
    final ha2 = h('GET:$target');
    final response = qop
        ? h('$ha1:$nonce:$nc:$_cnonce:auth:$ha2')
        : h('$ha1:$nonce:$ha2');
    final parts = [
      if (userhash) ...[
        'username=${quote(h('$user:$realm'))}',
        'userhash=true',
      ] else if (user.codeUnits.any((c) => c > 127))
        "username*=UTF-8''${Uri.encodeComponent(user)}"
      else
        'username=${quote(user)}',
      'realm=${quote(realm)}',
      'nonce=${quote(nonce)}',
      'uri=${quote(target)}',
      'algorithm=${algorithm.replaceFirst('-SESS', '-sess')}',
      if (qop) ...['qop=auth', 'nc=$nc'],
      if (qop || session) 'cnonce=${quote(_cnonce)}',
      if (info['opaque'] case final opaque?) 'opaque=${quote(opaque)}',
      'response="$response"',
    ];
    return 'Digest ${parts.join(', ')}';
  }
}
