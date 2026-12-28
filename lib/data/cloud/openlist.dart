import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/diagnostics/cloud_opening_trace.dart';
import 'webdav.dart';

const cloudChannel = MethodChannel('taletin/cloud');
const includeOpenList = bool.fromEnvironment(
  'GT_INCLUDE_OPENLIST',
  defaultValue: true,
);
final baiduStart = Uri.https('api.oplist.org', '/baiduyun/requests', {
  'driver_txt': 'baiduyun_go',
  'server_use': 'true',
  'client_uid': '',
  'client_key': '',
});

typedef BaiduGrant = ({String access, String refresh});

/// 授权令牌每次登录都会变化，不能用令牌、昵称或显示名称判断是否是同一网盘。
/// 只保留账号数字标识的摘要；不记录请求地址、响应或凭据。
Future<String> baiduIdentity(String access) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final uri = Uri.https('pan.baidu.com', '/rest/2.0/xpan/nas', {
      'method': 'uinfo',
      'access_token': access,
    });
    final req = await http.getUrl(uri);
    req.followRedirects = false;
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final json = jsonDecode(
        await utf8.decoder
            .bind(res)
            .join()
            .timeout(const Duration(seconds: 10)),
      ) as Map;
      final uk = json['uk']?.toString();
      if (json['errno'] == 0 &&
          uk != null &&
          RegExp(r'^[1-9][0-9]*$').hasMatch(uk)) {
        return cloudKey('baidu:$uk');
      }
    }
  } on Exception {
    // HttpException 可能带有授权请求参数，不能转存到诊断日志。
  } finally {
    http.close(force: true);
  }
  throw const CloudError('百度账号信息获取失败，请重新授权');
}

BaiduGrant? parseBaiduCallback(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'api.oplist.org' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      uri.path != '/' ||
      uri.fragment.isEmpty) {
    return null;
  }
  try {
    final raw = Uri.decodeComponent(uri.fragment);
    final data = jsonDecode(
      raw.startsWith('{')
          ? raw
          : utf8.decode(base64Url.decode(base64Url.normalize(raw))),
    ) as Map;
    final refresh = data['refresh_token'] ?? data['RefreshToken'];
    final access = data['access_token'] ?? data['AccessToken'];
    if (data['driver_txt'] != 'baiduyun_go' ||
        refresh is! String ||
        refresh.isEmpty ||
        access is! String ||
        access.isEmpty) {
      throw const FormatException();
    }
    return (access: access, refresh: refresh);
  } catch (_) {
    throw const CloudError('百度授权未完成，请重新登录');
  }
}

typedef _Call = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _Free = Void Function(Pointer<Utf8>);

/// 建立挂载时驱动会校验令牌，放在后台执行；书籍字节只通过 WebDAV 传输。
Future<Map<String, String>> invokeOpenList(
  Map<String, Object> arguments, {
  String? library,
}) => Isolate.run(() {
  final handle = DynamicLibrary.open(
    library ??
        (Platform.isAndroid
            ? 'libtaletin_openlist.so'
            : p.join(
                p.dirname(Platform.resolvedExecutable),
                'taletin_openlist.dll',
              )),
  );
  final call = handle.lookupFunction<_Call, _Call>('TaleTinOpenList');
  final free = handle.lookupFunction<_Free, void Function(Pointer<Utf8>)>(
    'TaleTinFree',
  );
  final data = jsonEncode(arguments).toNativeUtf8();
  try {
    final output = call(data);
    try {
      final result = Map<String, String>.from(
        jsonDecode(output.toDartString()) as Map,
      );
      if (result['error'] != null) {
        throw const CloudError('无法连接百度网盘，请检查网络或重新授权');
      }
      return result;
    } finally {
      free(output);
    }
  } finally {
    malloc.free(data);
  }
});

/// 每个百度账号有独立的本机地址。最后一个使用者退出后再停服务，避免打断下载。
class BaiduMount {
  BaiduMount(this.id, this.save);
  final String id;
  final Future<void> Function(BaiduGrant) save;
  Timer? _timer;
  Future<Map<String, String>>? _ready;
  Future<void> _operations = Future.value();
  int _users = 0;
  BaiduGrant? _last;
  Future<void> _queue(Future<void> Function() work) {
    final value = _operations.then((_) => work());
    _operations = value.catchError((Object _) {});
    return value;
  }

  Future<void> _sync(Map<String, String> output) async {
    final grant = (access: output['access']!, refresh: output['refresh']!);
    if (grant != _last) {
      await save(grant);
      _last = grant;
    }
  }

  Future<DavClient> acquire(BaiduGrant grant) async {
    _timer?.cancel();
    _users++;
    try {
      await _operations;
      final data = await (_ready ??= invokeOpenList({
        'method': 'start',
        'id': id,
        'access': grant.access,
        'refresh': grant.refresh,
        'timing': CloudOpeningTrace.enabled,
        'serialProbe': CloudOpeningTrace.control,
      }));
      // start 的结果会被复用，不能让其中的旧令牌覆盖后续轮换。
      if (_last == null) await _queue(() => _sync(data));
      return DavClient(
        data['url']!,
        'reader',
        data['password']!,
        embedded: true,
      );
    } catch (_) {
      _users--;
      if (_users == 0) await stop();
      rethrow;
    }
  }

  Future<void> sync() => _queue(() async {
    if (_ready == null) return;
    await _sync(await invokeOpenList({'method': 'state', 'id': id}));
  });
  Future<void> release() async {
    try {
      await sync();
    } finally {
      if (--_users == 0) {
        _timer = Timer(const Duration(minutes: 2), () => stop().ignore());
      }
    }
  }

  Future<void> stop() => _queue(() async {
    if (_users != 0) throw const CloudError('账号正在使用，请稍后再试');
    _timer?.cancel();
    if (_ready != null) {
      _ready = null;
      _last = null;
      await invokeOpenList({'method': 'stop', 'id': id});
    }
  });
}
