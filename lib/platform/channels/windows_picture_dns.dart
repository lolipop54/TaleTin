import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

// DnsQueryEx 接受网卡编号，可直接询问该网卡已有的 DNS。同步系统调用放在工作 isolate。
final class _Request extends Struct {
  @Uint32()
  external int version;
  external Pointer<Utf16> name;
  @Uint16()
  external int type;
  @Uint64()
  external int options;
  external Pointer<Void> servers;
  @Uint32()
  external int interfaceIndex;
  external Pointer<Void> callback;
  external Pointer<Void> context;
}

final class _Result extends Struct {
  @Uint32()
  external int version;
  @Int32()
  external int status;
  @Uint64()
  external int options;
  external Pointer<_Record> records;
  external Pointer<Void> reserved;
}

final class _Record extends Struct {
  external Pointer<_Record> next;
  external Pointer<Utf16> name;
  @Uint16()
  external int type;
  @Uint16()
  external int length;
  @Uint32()
  external int flags;
  @Uint32()
  external int ttl;
  @Uint32()
  external int reserved;
  @Array(16)
  external Array<Uint8> address;
}

final _dns = DynamicLibrary.open('dnsapi.dll');
final _query = _dns
    .lookupFunction<
      Int32 Function(Pointer<_Request>, Pointer<_Result>, Pointer<Void>),
      int Function(Pointer<_Request>, Pointer<_Result>, Pointer<Void>)
    >('DnsQueryEx');
final _free = _dns
    .lookupFunction<
      Void Function(Pointer<Void>, Int32),
      void Function(Pointer<Void>, int)
    >('DnsFree');

List<int> _interfaces(Arena arena) {
  final size = arena<Uint32>()..value = 15 * 1024;
  for (var attempt = 0; attempt < 3; attempt++) {
    final buffer = arena<Uint8>(size.value).cast<win.IP_ADAPTER_ADDRESSES_LH>();
    final code = win.GetAdaptersAddresses(
      win.AF_UNSPEC,
      win.GAA_FLAG_INCLUDE_GATEWAYS,
      buffer,
      size,
    );
    if (code == win.ERROR_BUFFER_OVERFLOW) continue;
    if (code != 0) break;
    return [
      for (var p = buffer; p != nullptr; p = p.ref.Next)
        if (p.ref.OperStatus == win.IfOperStatusUp &&
            (p.ref.IfType == 6 || p.ref.IfType == 71) &&
            p.ref.FirstGatewayAddress != nullptr &&
            p.ref.FirstDnsServerAddress != nullptr)
          p.ref.Anonymous1.Anonymous.IfIndex,
    ];
  }
  return [];
}

(List<String>, int) _lookup(String host) => using((arena) {
  final request = arena<_Request>();
  request.ref
    ..version = 1
    ..name = host.toNativeUtf16(allocator: arena)
    // 只接受 DNS 在线完整域名查询，跳过系统缓存、NetBIOS 和组播。
    ..options = 0x0008 | 0x0080 | 0x0100 | 0x0800 | 0x1000;
  for (final index in _interfaces(arena)) {
    final addresses = <String>[];
    var ttl = 60;
    request.ref.interfaceIndex = index;
    for (final type in [1, 28]) {
      request.ref.type = type;
      final result = arena<_Result>()..ref.version = 1;
      final code = _query(request, result, nullptr);
      final records = result.ref.records;
      try {
        if (code != 0) continue;
        for (var p = records; p != nullptr; p = p.ref.next) {
          final r = p.ref;
          final length = type == 1 ? 4 : 16;
          if (r.type != type || r.flags & 3 != 1 || r.length != length) {
            continue;
          }
          final bytes = Uint8List.fromList([
            for (var i = 0; i < length; i++) r.address[i],
          ]);
          addresses.add(InternetAddress.fromRawAddress(bytes).address);
          if (r.ttl < ttl) ttl = r.ttl;
        }
      } finally {
        if (records != nullptr) _free(records.cast(), 1);
      }
    }
    if (addresses.isNotEmpty) return (addresses, ttl);
  }
  return (<String>[], 0);
});

final _pending = <String, Future<List<InternetAddress>>>{};
final _recent = <String, (DateTime, List<InternetAddress>)>{};

Future<List<InternetAddress>> windowsPictureAddresses(String host) {
  final saved = _recent[host];
  if (saved != null && DateTime.now().isBefore(saved.$1)) {
    return Future.value(saved.$2);
  }
  return _pending.putIfAbsent(host, () async {
    try {
      final (ips, ttl) = await Isolate.run(() => _lookup(host));
      final addresses = ips.map(InternetAddress.new).toList(growable: false);
      if (ttl > 0) {
        if (_recent.length >= 64) _recent.remove(_recent.keys.first);
        _recent[host] = (DateTime.now().add(Duration(seconds: ttl)), addresses);
      }
      return addresses;
    } finally {
      _pending.remove(host);
    }
  });
}
