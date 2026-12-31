/// EPUB 容器访问：ZIP 打开、条目定位与安全防护。
///
/// 防护口径（设计文档 6.1「阈值双重校验」）：
/// - 条目数在解压前检查；
/// - 单条目与总输出做「声明值预检 + 实际输出累计」双重校验；
/// - 条目路径统一规范化，越出根目录的路径（路径穿越）直接拒绝；
/// - 条目按需解压，用完立即释放，不同时把整本书的解压内容留在内存里。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:mobi_native/mobi_native.dart';
import 'package:direct_read_rust/direct_read_rust.dart';

import '../../../core/errors/import_error.dart';
import '../../../core/diagnostics/import_timing.dart';
import '../../normalization/text_decoding.dart';

/// The reader needs named entries, not a particular container representation.
abstract interface class PublicationEntries {
  Map<String, int> get sizes;
  Uint8List readBytes(String path);
  void close();
}

/// 支持小批处理的出版物仍保留单条读取，阅读时不必为了批量而预读邻章。
abstract interface class BatchedPublicationEntries
    implements PublicationEntries {
  List<Uint8List> readBytesBatch(List<String> paths);
}

abstract interface class MobiRendition {
  int get mobiVersion;
  bool? splitContainsAnchor(String path, String fragment);
}

class EpubArchive {
  // 直接读取采用 native 已选中的正文版本。目录是旧格式重建的私有目录。
  late final bool legacyMobi = _legacyMobi();
  bool _legacyMobi() {
    if (_entries case MobiRendition source) return source.mobiVersion < 8;
    if (_directory == null) return false;
    final version = File(p.join(p.dirname(_directory), 'mobi-version'));
    if (version.existsSync()) {
      return (int.tryParse(version.readAsStringSync().trim()) ?? 8) < 8;
    }
    // 早期解包目录缺少版本记录。从原书头部取得解码器选择的正文，不扫描文字或重做索引。
    final path = mobiSource;
    if (path == null || !File(path).existsSync()) return false;
    try {
      final native = DirectMobi(path);
      try {
        return native.version < 8;
      } finally {
        native.close();
      }
    } on MobiReadFailure {
      return false;
    }
  }

  final String? mobiSource;

  /// 有分段索引的 MOBI 可直接核对锚点，无需再解压和遍历目标正文。
  bool? mobiSplitContainsAnchor(String path, String fragment) =>
      switch (_entries) {
        MobiRendition source => source.splitContainsAnchor(path, fragment),
        _ => null,
      };

  EpubArchive._(this._archive, this._input)
    : mobiSource = null,
      _directory = null,
      _entries = null,
      digests = const {};

  /// MOBI 重建后的出版物从私有目录读取，使用 Kindle 的输出限额。
  EpubArchive.directory(String root, {this.digests = const {}, this.mobiSource})
    : _directory = p.normalize(p.absolute(root)),
      _entries = null,
      _archive = null,
      _input = null;

  EpubArchive.entries(PublicationEntries entries)
    : mobiSource = null,
      _entries = entries,
      _directory = null,
      _archive = null,
      _input = null,
      digests = const {};

  final Archive? _archive;
  final InputFileStream? _input;
  final String? _directory;
  final PublicationEntries? _entries;
  final Map<String, String> digests;
  ImportTiming? importTiming;
  NativeInflater? _inflater;

  /// 条目数上限
  static const int maxEntries = 20000;

  /// 单条目解压后上限
  static const int maxEntryBytes = 50 * 1024 * 1024;

  static const int maxEpubTotalBytes = 4 * 1024 * 1024 * 1024;
  static const int maxMobiTotalBytes = 1024 * 1024 * 1024;

  /// EPUB 直接打开 ZIP。Kindle 的按记录读取和旧版解包目录沿用相同限额。
  int get maxTotalBytes =>
      _archive != null ? maxEpubTotalBytes : maxMobiTotalBytes;

  int _totalWritten = 0;
  int get decodedBytes => _totalWritten;
  bool get supportsBatchRead => _entries is BatchedPublicationEntries;

  List<Uint8List> readBytesBatch(List<String> paths) {
    final entries = _entries;
    if (entries is! BatchedPublicationEntries) {
      return [for (final path in paths) readBytes(path)];
    }
    final names = <String>[];
    for (final path in paths) {
      final entry = find(path);
      if (entry == null) {
        throw ImportFailure(ImportErrorCode.invalidContainer, '缺少 $path');
      }
      _checkDeclaredSize(entry, path);
      names.add(entry.name);
    }
    List<Uint8List> read() => entries.readBytesBatch(names);
    final result =
        importTiming?.detail('zip_entry_read_inflate', read) ?? read();
    for (final bytes in result) {
      _totalWritten += bytes.length;
      if (bytes.length > maxEntryBytes || _totalWritten > maxTotalBytes) {
        throw const ImportFailure(ImportErrorCode.unsafeArchive, '正文与资源超出上限');
      }
    }
    return result;
  }

  /// 打开 ZIP。非 ZIP 内容会在这里抛出 `invalidContainer`。
  static EpubArchive open(String path) {
    final input = InputFileStream(path);
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(
        input,
        callback: (entry) {
          // 流式 ZIP 的尾部尺寸可能截断。archive 会用它覆盖中央目录的值，
          // 导入统计、延迟加载的图片和正文读取都按中央目录里的大小检查。
          final raw = entry.rawContent;
          if (raw is ZipFile && raw.flags & 8 != 0) {
            final size = raw.header?.uncompressedSize;
            if (size == null || size < 0) {
              throw const FormatException('ZIP 目录中的文件大小无效');
            }
            entry.size = size;
          }
        },
      );
    } catch (error) {
      input.closeSync();
      throw ImportFailure(ImportErrorCode.invalidContainer, 'ZIP 解析失败');
    }
    if (archive.files.length > maxEntries) {
      input.closeSync();
      throw const ImportFailure(ImportErrorCode.unsafeArchive, '文件条目过多');
    }
    return EpubArchive._(archive, input);
  }

  int get entryCount => _entries?.sizes.length ?? _archive?.files.length ?? 0;

  /// 全部条目路径（归档内相对路径）。用于一次性列出书内 CSS，供统一 CSS
  /// 解析在规则原位置展开 `@import`；不读取内容。
  Iterable<String> get entryPaths sync* {
    final entries = _entries;
    if (entries != null) {
      yield* entries.sizes.keys;
      return;
    }
    final root = _directory;
    if (root != null) {
      final directory = Directory(root);
      if (directory.existsSync()) {
        for (final file in directory.listSync(recursive: true)) {
          if (file is! File) continue;
          final relative = p.relative(file.path, from: root);
          yield relative.replaceAll('\\', '/');
        }
      }
      return;
    }
    for (final entry in _archive?.files ?? const <ArchiveFile>[]) {
      if (!entry.isDirectory) yield entry.name;
    }
  }

  /// 按规范化后的归档内路径查找条目。
  ArchiveFile? find(String entryPath) {
    final normalized = normalizeEntryPath(entryPath);
    if (normalized == null) return null;
    final entries = _entries;
    if (entries != null) {
      final size = entries.sizes[normalized];
      return size == null
          ? null
          : ArchiveFile.noCompress(normalized, size, const <int>[]);
    }
    final root = _directory;
    if (root != null) {
      final file = File(p.join(root, normalized));
      if (!p.isWithin(root, file.path) || !file.existsSync()) return null;
      return ArchiveFile.noCompress(
        normalized,
        file.lengthSync(),
        const <int>[],
      );
    }
    final entry = _archive!.find(normalized);
    if (entry == null || entry.isDirectory) return null;
    return entry;
  }

  bool contains(String entryPath) => find(entryPath) != null;

  /// 读取条目内容；[limit] 用于只读文件头的情况。
  Uint8List readBytes(String entryPath, {int? limit}) =>
      importTiming?.detail(
        'zip_entry_read_inflate',
        () => _readBytes(entryPath, limit: limit),
      ) ??
      _readBytes(entryPath, limit: limit);

  Uint8List _readBytes(String entryPath, {int? limit}) {
    final entry = find(entryPath);
    if (entry == null) {
      throw ImportFailure(ImportErrorCode.invalidContainer, '缺少 $entryPath');
    }
    _checkDeclaredSize(entry, entryPath);
    if (_entries != null) {
      final bytes = _entries.readBytes(entry.name);
      _totalWritten += bytes.length;
      if (bytes.length > maxEntryBytes || _totalWritten > maxTotalBytes) {
        throw const ImportFailure(ImportErrorCode.unsafeArchive, '正文与资源超出上限');
      }
      return limit != null && bytes.length > limit
          ? Uint8List.sublistView(bytes, 0, limit)
          : bytes;
    }
    if (_directory != null) {
      final bytes = File(p.join(_directory, entry.name)).readAsBytesSync();
      if (digests.isNotEmpty &&
          sha256.convert(bytes).toString() != digests[entry.name]) {
        throw const ImportFailure(
          ImportErrorCode.invalidContainer,
          '重建的正文或资源损坏，请重新解析',
        );
      }
      _totalWritten += bytes.length;
      if (_totalWritten > maxTotalBytes) {
        throw const ImportFailure(ImportErrorCode.unsafeArchive, '正文与资源超出上限');
      }
      return limit != null && bytes.length > limit
          ? Uint8List.sublistView(bytes, 0, limit)
          : bytes;
    }
    // 保留指向 ZIP 原文件的压缩条目，只返回本次解压的字节。
    // 不把解压结果挂在 ArchiveFile 上，也不 clear 掉再次读取所需的信息。
    final raw = entry.rawContent;
    // 保留 ZipFile 上原始的尾部记录。只有两处尺寸冲突时才额外核验 CRC，
    // 使用本次解压的完整字节，不能只验证调用方要求的文件头。
    final header = raw is ZipFile ? raw.header : null;
    final verify =
        raw is ZipFile &&
        header != null &&
        (raw.uncompressedSize != header.uncompressedSize ||
            raw.compressedSize != header.compressedSize);
    if (verify &&
        raw.compressionMethod == CompressionType.none &&
        header.compressedSize != entry.size) {
      throw ImportFailure(
        ImportErrorCode.invalidContainer,
        '条目长度不符：$entryPath',
      );
    }
    Uint8List? bytes;
    // Keep archive's ZIP indexing and encryption handling. Only replace raw
    // DEFLATE expansion; stored/BZip2 entries keep their existing behavior.
    if (ProcessingFeatures.nativeInflate &&
        raw is ZipFile &&
        raw.compressionMethod == CompressionType.deflate) {
      final compressed = raw.getStream(decompress: false);
      final position = compressed.position;
      try {
        _inflater ??= NativeInflater();
        bytes = _inflater!.decode(
          compressed.toUint8List(),
          verify ? entry.size : maxEntryBytes,
        );
      } on NativeInflateLimit {
        if (verify && entry.size < maxEntryBytes) {
          throw ImportFailure(
            ImportErrorCode.invalidContainer,
            '条目长度不符：$entryPath',
          );
        }
        throw const ImportFailure(ImportErrorCode.unsafeArchive, '单条资源过大');
      } on FormatException {
        throw const ImportFailure(ImportErrorCode.invalidContainer, '条目无法解压');
      } finally {
        compressed.setPosition(position);
      }
    } else {
      bytes = raw?.getStream().toUint8List();
    }
    if (bytes == null) {
      throw ImportFailure(ImportErrorCode.invalidContainer, '条目无法解压');
    }
    if (bytes.length > maxEntryBytes) {
      throw ImportFailure(ImportErrorCode.unsafeArchive, '单条资源过大');
    }
    if (verify &&
        (bytes.length != entry.size || getCrc32(bytes) != header.crc32)) {
      throw ImportFailure(
        ImportErrorCode.invalidContainer,
        '条目内容校验失败：$entryPath',
      );
    }
    _totalWritten += bytes.length;
    if (_totalWritten > maxTotalBytes) {
      throw const ImportFailure(ImportErrorCode.unsafeArchive, '解压内容超出上限');
    }
    if (limit != null && bytes.length > limit) {
      return Uint8List.sublistView(bytes, 0, limit);
    }
    return bytes;
  }

  /// 读取文本条目：按 BOM / UTF-8 解码（EPUB 内部文档通常是 UTF-8）。
  String readText(String entryPath) {
    final bytes = readBytes(entryPath);
    return importTiming?.detail(
          'text_decode_transfer',
          () => decodeTextBytes(bytes),
        ) ??
        decodeTextBytes(bytes);
  }

  /// 把资源条目写到目标文件。目标已存在时跳过，避免同一图片重复写盘。
  ///
  /// 返回目标文件是否已存在（已跳过）。
  bool extractTo(String entryPath, String targetPath, {int? limit}) {
    final entry = find(entryPath);
    if (entry == null) {
      throw ImportFailure(ImportErrorCode.invalidContainer, '缺少 $entryPath');
    }
    final file = File(targetPath);
    if (file.existsSync()) return true;
    final bytes = readBytes(entryPath);
    if (limit != null && bytes.length > limit) {
      throw ImportFailure(ImportErrorCode.unsafeArchive, '单条资源过大');
    }
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: false);
    return true;
  }

  void close() {
    _entries?.close();
    _inflater?.close();
    for (final file in _archive?.files ?? <ArchiveFile>[]) {
      file.clear();
    }
    _input?.closeSync();
  }

  /// 清零解压总量累计。
  ///
  /// 总输出上限（[maxTotalBytes]）是防解压炸弹用的。原书排版模式会长期持有
  /// 同一个归档并反复读同一批资源，累计值迟早触顶；换章时重置一次，预算按
  /// 「一章 + 它的资源」计算，仍远低于上限，防护不失效。
  void resetTotalBudget() => _totalWritten = 0;

  /// 声明值预检：压缩包可能在头部伪造极小的解压尺寸。
  void _checkDeclaredSize(ArchiveFile entry, String entryPath) {
    if (entry.size > maxEntryBytes) {
      throw ImportFailure(ImportErrorCode.unsafeArchive, '单条内容声明过大：$entryPath');
    }
  }
}

/// 归档内路径规范化。
///
/// 统一分隔符、去掉 `./`、合并 `..`；越出根目录或绝对路径返回 null
/// （设计文档 6.1：阻止 ZIP 路径穿越）。
String? normalizeEntryPath(String path) {
  var value = path.replaceAll('\\', '/').trim();
  if (value.isEmpty) return null;
  if (value.startsWith('/')) return null;
  // 去掉查询与片段，EPUB 内部引用可能带 #fragment
  final hash = value.indexOf('#');
  if (hash >= 0) value = value.substring(0, hash);
  final query = value.indexOf('?');
  if (query >= 0) value = value.substring(0, query);
  if (value.isEmpty) return null;
  final normalized = p.posix.normalize(value);
  if (normalized == '..' || normalized.startsWith('../')) return null;
  return normalized;
}

/// 以归档内某个文件为基准解析相对引用，返回规范化路径。
String? resolveEntryPath(String baseFile, String href) {
  // EPUB 常直接写中文路径或 #中文锚点；decodeFull 只接受 ASCII URI。
  // 先由 Uri 编码原始中文，再解码，兼容中文与已有 % 编码混写的链接。
  final reference = href.replaceAll('\\', '/');
  // 某些 EPUB 的同目录文件名含冒号，且冒号前的字符不可能是 URI 协议。
  // 加 ./ 后按相对路径解析；合法协议及 // 外部地址仍由下方判断拒绝。
  final uri =
      Uri.tryParse(reference) ??
      (reference.startsWith('/') ? null : Uri.tryParse('./$reference'));
  if (uri == null) return null;
  // 内嵌脚注图和外部 URL 不属于 ZIP 条目；导入与位置对照必须一起跳过。
  if (uri.hasScheme || uri.hasAuthority) return null;
  final decoded = Uri.decodeFull(uri.toString());
  if (decoded.startsWith('/')) return normalizeEntryPath(decoded.substring(1));
  final dir = p.posix.dirname(baseFile);
  return normalizeEntryPath(dir == '.' ? decoded : p.posix.join(dir, decoded));
}
