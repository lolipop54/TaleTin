import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class CloudError implements Exception {
  const CloudError(this.message);
  final String message;
  bool get temporary => false;
  @override
  String toString() => message;
}

/// 短暂断网、限流和服务端维护不会改变已确认的文件版本。
/// 有缓存的章节可以继续读，等缺少内容或重试索引时再校验。
bool isTemporaryRemoteError(Object error) =>
    error is CloudError && error.temporary ||
    error is SocketException ||
    error is TimeoutException ||
    error is HttpException;

class NoRange extends CloudError {
  const NoRange() : super('该服务不支持按需读取，请下载后阅读');
}

const changedFile = CloudError('网盘文件已变化，请刷新目录重新打开');
String cloudKey(String value) => sha256.convert(utf8.encode(value)).toString();

/// path 是账号内稳定的来源标识。网盘使用解码后的相对路径，书库使用不含凭据的
/// 书目和格式摘要。网络地址只由连接解析，不能用临时地址作为书架或缓存的键。
class RemoteEntry {
  const RemoteEntry(
    this.path, {
    this.directory = false,
    this.size,
    this.etag,
    this.modified,
  });
  final String path;
  final bool directory;
  final int? size;
  final String? etag, modified;
  String get name => p.posix.basename(path);
  String get ext => p.posix.extension(name).toLowerCase();
  bool get image =>
      const {'.jpg', '.png', '.jpeg', '.webp', '.bmp', '.gif'}.contains(ext);
  bool get book => const {
    '.txt',
    '.epub',
    '.mobi',
    '.azw3',
    '.pdf',
    '.cbz',
    '.zip',
  }.contains(ext);
  String? get version => etag == null && modified == null
      ? null
      : jsonEncode([size, etag, modified]);
  String? get strongTag => etag?.startsWith('"') == true ? etag : null;
}

/// 打开一本书所需的操作。list 只用于按页提供原图的漫画，书库分类单独浏览。
abstract interface class RemoteClient {
  Future<RemoteEntry> stat(String path, {String? expected});
  Future<List<RemoteEntry>> list(String path);
  Future<Uint8List> read(RemoteEntry file, int start, int length);
  Future<Uint8List> image(
    RemoteEntry file, {
    bool first = false,
    void Function()? onHeaders,
  });
  Future<Uint8List?> preview(RemoteEntry file);
  Future<void> download(
    RemoteEntry file,
    File part,
    int limit,
    void Function(int) progress, {
    void Function(int)? onSize,
  });
  void close();
}
