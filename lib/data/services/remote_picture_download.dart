import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../core/io/remote_picture.dart';
import '../../engine/parsers/epub/image_sniff.dart';
import '../../platform/channels/windows_picture_dns.dart';

/// 只传域名给界面。书外的新地址在读者确认前不会做 DNS 查询。
class PictureRedirect implements Exception {
  const PictureRedirect(this.host);
  final String host;
}

/// 一次请求拥有独立的连接、超时和字节预算，任何失败都在发布缓存文件之前结束。
class RemotePictureDownload {
  static const maxBytes = 12 * 1024 * 1024;
  final _client = HttpClient()
    ..autoUncompress = false
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'TaleTin';
  bool _closed = false;

  Future<List<InternetAddress>> resolveHost(String host) async =>
      pictureConnectionAddresses(
        await InternetAddress.lookup(host),
        adapterLookup: Platform.isWindows
            ? () => windowsPictureAddresses(host)
            : null,
      );

  void cancel() {
    _closed = true;
    _client.close(force: true);
  }

  Future<Uint8List> fetch(Uri initial, Set<String> hosts) async {
    _client.connectionFactory = (uri, proxy, port) async {
      final addresses = await resolveHost(uri.host)
          .timeout(const Duration(seconds: 8));
      if (_closed ||
          addresses.isEmpty ||
          !addresses.every(isPublicPictureAddress)) {
        throw const FormatException('图片来源没有可安全连接的公网地址');
      }
      // 连接已核验的 IP；TLS 仍使用原域名做 SNI 和证书核对。连接时不会再次查 DNS。
      Socket? active;
      bool cancelled = false;
      Future<Socket> connect() async {
        for (final address in addresses) {
          if (cancelled || _closed) break;
          try {
            final socket = active = await Socket.connect(
              address,
              443,
              timeout: const Duration(seconds: 4),
            );
            if (!cancelled && !_closed) {
              return await SecureSocket.secure(socket, host: uri.host);
            }
            socket.destroy();
          } on SocketException {
            active?.destroy();
          }
        }
        throw const SocketException('无法连接图片来源');
      }

      return ConnectionTask.fromSocket(connect(), () {
        cancelled = true;
        active?.destroy();
      });
    };
    final deadline = Timer(const Duration(seconds: 30), cancel);
    try {
      var uri = initial;
      for (var hop = 0; hop <= 4; hop++) {
        if (RemotePicture.address(uri.toString()) == null) {
          throw const FormatException('图片地址不安全');
        }
        if (!hosts.contains(uri.host)) throw PictureRedirect(uri.host);
        final request = await _client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'image/jpeg,image/png,image/webp',
        );
        final response = await request.close();
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) break;
          uri = uri.resolve(location);
          await response.listen(null).cancel();
          continue;
        }
        if (response.statusCode != 200) {
          throw FormatException('图片来源返回 HTTP ${response.statusCode}');
        }
        if (response.contentLength > maxBytes) {
          throw const FormatException('图片过大');
        }
        final data = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (data.length + chunk.length > maxBytes) {
            throw const FormatException('图片过大');
          }
          data.add(chunk);
        }
        final bytes = data.takeBytes();
        await validatePicture(bytes, response.headers.contentType?.mimeType);
        return bytes;
      }
      throw const FormatException('图片重定向过多');
    } finally {
      deadline.cancel();
      cancel();
    }
  }
}

/// 仅代理专用的整组虚拟地址可以复查。私网或混合结果维持拒绝。
Future<List<InternetAddress>> pictureConnectionAddresses(
  List<InternetAddress> system, {
  Future<List<InternetAddress>> Function()? adapterLookup,
}) async {
  var addresses = system;
  if (adapterLookup != null &&
      system.isNotEmpty &&
      system.every((address) {
        final b = address.rawAddress;
        return b.length == 4 && b[0] == 198 && (b[1] == 18 || b[1] == 19);
      })) {
    addresses = await adapterLookup();
  }
  return addresses.every(isPublicPictureAddress) ? addresses : [];
}

bool isPublicPictureAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (b.length == 16) {
    // 只接受全球单播，排除文档、特殊用途及带有嵌入式 IPv4 的过渡网段。
    return b[0] >> 5 == 1 &&
        !(b[0] == 0x20 &&
            (b[1] == 2 ||
                b[1] == 1 && (b[2] < 2 || b[2] == 0x0d && b[3] == 0xb8))) &&
        !(b[0] == 0x3f && b[1] == 0xff);
  }
  return !(b[0] == 0 ||
      b[0] == 10 ||
      b[0] == 127 ||
      b[0] >= 224 ||
      b[0] == 100 && b[1] >= 64 && b[1] < 128 ||
      b[0] == 169 && b[1] == 254 ||
      b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
      b[0] == 192 &&
          (b[1] == 168 ||
              b[1] == 0 && (b[2] == 0 || b[2] == 2) ||
              b[1] == 88 && b[2] == 99) ||
      b[0] == 198 && (b[1] == 18 || b[1] == 19 || b[1] == 51 && b[2] == 100) ||
      b[0] == 203 && b[1] == 0 && b[2] == 113);
}

Future<void> validatePicture(Uint8List bytes, String? mime) async {
  final format = sniffBitmapMime(bytes);
  if (!const {'image/jpeg', 'image/png', 'image/webp'}.contains(format) ||
      mime != null && mime != 'application/octet-stream' && mime != format) {
    throw const FormatException('不支持的图片格式');
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 16384 ||
          descriptor.height > 16384 ||
          descriptor.width * descriptor.height > 24000000) {
        throw const FormatException('图片像素过多');
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: 1,
        targetHeight: 1,
      );
      try {
        if (codec.frameCount != 1) throw const FormatException('不支持动画插图');
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
