import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show
        InputStream,
        InputFileStream,
        InputMemoryStream,
        ZipFileHeader,
        getCrc32;
import 'package:direct_read_rust/direct_read_rust.dart';
import 'package:path/path.dart' as p;

import '../../../core/errors/import_error.dart';
import '../../../domain/models/book.dart';
import '../epub/epub_archive.dart';

const _extensions = {'.jpg', '.jpeg', '.png', '.webp', '.bmp', '.gif'};

/// 只建立中央目录。原文件名不做 URI 解码，#、?、% 和非 ASCII 字符都是名称的一部分。
/// 本地文件和网盘共用 ZIP 路径、安全上限、目录解析及本地头校验。
class PictureZipDirectory {
  final _files = <String, ZipFileHeader>{};
  final images = <String>[];
  int _directoryStart = 0;
  String? metadata;
  bool epub = false;
  bool _otherContainer = false;
  int _unrelated = 0;
  bool get isPictureCollection =>
      !epub && !_otherContainer && images.isNotEmpty;
  bool get suggestImport => isPictureCollection && images.length > _unrelated;

  ZipFileHeader entry(String name) =>
      _files[name] ?? (throw const FormatException('缺少压缩条目'));
  Map<String, int> get sizes => {
    for (final item in _files.entries) item.key: item.value.uncompressedSize,
  };

  void parseDirectory(Uint8List bytes, int count, int offset) {
    final size = bytes.length;
    _directoryStart = offset;
    final dir = InputMemoryStream(bytes);
    final table = ByteData.sublistView(bytes);
    var total = 0;
    for (var i = 0; i < count; i++) {
      final start = dir.position;
      if (dir.length < 46 || dir.readUint32() != ZipFileHeader.signature) {
        throw const FormatException('ZIP 目录截断');
      }
      final n = table.getUint16(start + 28, Endian.little);
      final next =
          start +
          46 +
          n +
          table.getUint16(start + 30, Endian.little) +
          table.getUint16(start + 32, Endian.little);
      if (n == 0 || n > 4096 || next > size) {
        throw const FormatException('ZIP 文件名无效');
      }
      final header = ZipFileHeader()..read(dir);
      if (dir.position != next) throw const FormatException('ZIP 目录条目无效');
      final name = _name(
        Uint8List.sublistView(bytes, start + 46, start + 46 + n),
        header,
      );
      final parts = name.split('/');
      if (name.isEmpty ||
          name.startsWith('/') ||
          name.contains('\x00') ||
          RegExp(r'^[a-zA-Z]:').hasMatch(name) ||
          parts.contains('..') ||
          parts.length > 64 ||
          _files.containsKey(name) ||
          header.diskNumberStart != 0 ||
          (header.externalFileAttributes >> 16 & 0xf000) == 0xa000 ||
          header.localHeaderOffset < 0 ||
          header.localHeaderOffset + 30 > offset) {
        throw const ImportFailure(
          ImportErrorCode.unsafeArchive,
          '压缩包包含越界、重复路径或链接',
        );
      }
      if (header.generalPurposeBitFlag & 0x41 != 0 ||
          header.compressionMethod == 99) {
        throw const ImportFailure(
          ImportErrorCode.unsupportedFormat,
          '不支持加密的图片集',
        );
      }
      if (!const {0, 8}.contains(header.compressionMethod)) {
        throw const ImportFailure(
          ImportErrorCode.unsupportedFormat,
          '不支持此 ZIP 压缩方式',
        );
      }
      total += header.uncompressedSize;
      if (header.uncompressedSize < 0 ||
          header.uncompressedSize > EpubArchive.maxEntryBytes ||
          header.compressedSize < 0 ||
          header.compressedSize > EpubArchive.maxEntryBytes + 1024 * 1024 ||
          total > EpubArchive.maxEpubTotalBytes) {
        throw const ImportFailure(
          ImportErrorCode.unsafeArchive,
          '图片文件过大或解压后总大小超限',
        );
      }
      _files[name] = header;
      if (name.endsWith('/') ||
          parts.any((s) => s.startsWith('.') || s == '__MACOSX')) {
        continue;
      }
      final lower = name.toLowerCase();
      final file = parts.last.toLowerCase();
      if (lower == 'meta-inf/container.xml' || lower.endsWith('.opf')) {
        epub = true;
      }
      if (const {
        '[content_types].xml',
        'androidmanifest.xml',
        'classes.dex',
        'meta-inf/manifest.mf',
        'word/document.xml',
        'xl/workbook.xml',
        'ppt/presentation.xml',
        'content.xml',
        'resources.arsc',
      }.contains(lower)) {
        _otherContainer = true;
      }
      if (file == 'comicinfo.xml') {
        if (metadata == null || name.length < metadata!.length) metadata = name;
      } else if (_extensions.contains(p.posix.extension(lower))) {
        images.add(name);
      } else if (!const {
            'thumbs.db',
            'desktop.ini',
            'mimetype',
          }.contains(file) &&
          !const {
            '.txt',
            '.nfo',
            '.xml',
            '.json',
          }.contains(p.posix.extension(lower))) {
        _unrelated++;
      }
    }
    if (!dir.isEOS) throw const FormatException('ZIP 目录数量不符');
  }

  String _name(Uint8List raw, ZipFileHeader header) {
    String value;
    try {
      value = utf8.decode(raw);
      // 少数 GBK 双字节（如“图”的 CD BC）恰好也是合法 UTF-8。
      // 仅未声明 UTF-8、出现罕用字符且旧编码能恢复中文时选择后者。
      if (header.generalPurposeBitFlag & 0x800 == 0 &&
          value.runes.any(
            (r) => r >= 0x370 && r <= 0x3ff || r >= 0x80 && r <= 0x9f,
          ) &&
          !RegExp(r'[一-鿿]').hasMatch(value)) {
        final legacy = decodeNativeText(raw, 'GB18030');
        if (!legacy.contains('\uFFFD') && RegExp(r'[一-鿿]').hasMatch(legacy)) {
          value = legacy;
        }
      }
    } on FormatException {
      if (header.generalPurposeBitFlag & 0x800 != 0) rethrow;
      value = decodeNativeText(raw, 'GB18030');
    }
    // 旧版压缩工具可能用本地编码，并在 0x7075 中另外提供 UTF-8 路径。
    final extra = header.extraField;
    if (extra != null && header.generalPurposeBitFlag & 0x800 == 0) {
      final fields = InputMemoryStream(extra);
      while (fields.length >= 4) {
        final id = fields.readUint16(), length = fields.readUint16();
        if (length > fields.length) break;
        final field = fields.readBytes(length);
        if (id == 0x7075 &&
            length > 5 &&
            field.readByte() == 1 &&
            field.readUint32() == getCrc32(raw)) {
          value = utf8.decode(field.toUint8List());
          break;
        }
      }
    }
    return value
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^(?:\./)+'), '')
        .replaceAll(RegExp('/+'), '/');
  }

  int payloadOffset(String name, ZipFileHeader h, InputStream local) {
    if (local.readUint32() != 0x04034b50) {
      throw const FormatException('ZIP 本地文件头损坏');
    }
    local.skip(2);
    if (local.readUint16() & 0x41 != 0 ||
        local.readUint16() != h.compressionMethod) {
      throw const FormatException('ZIP 本地文件头不一致');
    }
    local.skip(16);
    final n = local.readUint16(), extra = local.readUint16();
    final offset = h.localHeaderOffset + 30 + n + extra;
    if (n > 4096 ||
        offset + h.compressedSize > _directoryStart ||
        _name(local.readBytes(n).toUint8List(), h) != name) {
      throw const FormatException('ZIP 文件路径或位置不一致');
    }
    return offset;
  }
}

final class ImageArchiveEntries extends PictureZipDirectory {
  ImageArchiveEntries(String path) : _input = InputFileStream(path) {
    try {
      _readDirectory();
    } catch (_) {
      close();
      rethrow;
    }
  }

  final InputFileStream _input;
  final _offsets = <String, int>{};
  NativeInflater? _inflater;
  void _readDirectory() {
    final length = _input.length;
    if (length > 2 * 1024 * 1024 * 1024) {
      throw const ImportFailure(ImportErrorCode.tooLarge);
    }
    final tailSize = math.min(length, 65557);
    final tail = _input
        .subset(position: length - tailSize, length: tailSize)
        .toUint8List();
    final data = ByteData.sublistView(tail);
    int u16(int i) => data.getUint16(i, Endian.little);
    int u32(int i) => data.getUint32(i, Endian.little);
    var end = tail.length - 22;
    while (end >= 0 &&
        (u32(end) != 0x06054b50 || end + 22 + u16(end + 20) != tailSize)) {
      end--;
    }
    if (end < 0) throw const FormatException('ZIP 目录不完整');
    if (u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10)) {
      throw const FormatException('不支持分卷压缩包');
    }
    var count = u16(end + 10), size = u32(end + 12), offset = u32(end + 16);
    final endPosition = length - tailSize + end;
    if (count == 0xffff || size == 0xffffffff || offset == 0xffffffff) {
      if (endPosition < 20) throw const FormatException('ZIP64 目录不完整');
      _input.setPosition(endPosition - 20);
      if (_input.readUint32() != 0x07064b50 || _input.readUint32() != 0) {
        throw const FormatException('ZIP64 目录损坏');
      }
      final start = _input.readUint64();
      if (start < 0 ||
          start + 56 > endPosition - 20 ||
          _input.readUint32() != 1) {
        throw const FormatException('ZIP64 范围无效');
      }
      _input.setPosition(start);
      if (_input.readUint32() != 0x06064b50) {
        throw const FormatException('ZIP64 标记错误');
      }
      _input.skip(12);
      if (_input.readUint32() != 0 || _input.readUint32() != 0) {
        throw const FormatException('不支持分卷压缩包');
      }
      _input.skip(8);
      count = _input.readUint64();
      size = _input.readUint64();
      offset = _input.readUint64();
    }
    if (count < 0 ||
        count > EpubArchive.maxEntries ||
        size < 0 ||
        size > 32 * 1024 * 1024 ||
        offset < 0 ||
        offset + size > endPosition) {
      throw const ImportFailure(
        ImportErrorCode.unsafeArchive,
        'ZIP 目录体积或条目数超限',
      );
    }
    final bytes = _input.subset(position: offset, length: size).toUint8List();
    parseDirectory(bytes, count, offset);
    if (_files.containsKey('mimetype') &&
        _files['mimetype']!.uncompressedSize < 256) {
      final mime = ascii.decode(read('mimetype'), allowInvalid: true).trim();
      if (mime == 'application/epub+zip') {
        epub = true;
      } else if (mime.startsWith('application/vnd.')) {
        _otherContainer = true;
      }
    }
    if (_files.containsKey('manifest.json')) {
      final prefix = utf8.decode(
        read('manifest.json', prefix: 4096),
        allowMalformed: true,
      );
      if (prefix.contains('gtreader-backup') ||
          _files.keys.any((s) => s.startsWith('library/'))) {
        _otherContainer = true;
      }
    }
  }

  int _payload(String name, ZipFileHeader h) => _offsets.putIfAbsent(name, () {
    final local = _input.subset(
      position: h.localHeaderOffset,
      length: _directoryStart - h.localHeaderOffset,
    );
    return payloadOffset(name, h, local);
  });

  /// 探测尺寸时按小块读取压缩数据，只保留指定长度的文件头。整页读取单独核对长度及 CRC。
  Uint8List read(
    String name, {
    int? prefix,
    int limit = EpubArchive.maxEntryBytes,
  }) {
    final h = _files[name];
    if (h == null || h.uncompressedSize > limit) {
      throw const FormatException('图片资源缺失或过大');
    }
    final start = _payload(name, h);
    final raw = _input.subset(position: start, length: h.compressedSize);
    final Uint8List bytes;
    if (h.compressionMethod == 0) {
      if (h.uncompressedSize != h.compressedSize) {
        throw const FormatException('图片长度不符');
      }
      bytes = raw
          .readBytes(math.min(prefix ?? h.compressedSize, h.compressedSize))
          .toUint8List();
    } else if (prefix != null) {
      final output = _Prefix(prefix);
      final decoder = ZLibDecoder(raw: true).startChunkedConversion(output);
      try {
        while (!raw.isEOS && output.length < prefix) {
          decoder.add(raw.readBytes(math.min(1024, raw.length)).toUint8List());
        }
      } finally {
        try {
          decoder.close();
        } on FormatException {
          if (output.length < prefix) rethrow;
        }
      }
      bytes = output.bytes.takeBytes();
    } else {
      bytes = (_inflater ??= NativeInflater()).decode(
        raw.toUint8List(),
        h.uncompressedSize,
      );
    }
    if (prefix == null &&
        (bytes.length != h.uncompressedSize || getCrc32(bytes) != h.crc32)) {
      throw const FormatException('图片内容校验失败');
    }
    return bytes;
  }

  void close() {
    _inflater?.close();
    _input.closeSync();
  }
}

class _Prefix implements Sink<List<int>> {
  _Prefix(this.max);
  final int max;
  final bytes = BytesBuilder();
  int get length => bytes.length;
  @override
  void add(List<int> data) {
    if (length < max) {
      bytes.add(data.take(max - length).toList(growable: false));
    }
  }

  @override
  void close() {}
}

BookFormat resolveImageArchive((String, BookFormat) request) {
  try {
    final zip = ImageArchiveEntries(request.$1);
    try {
      if (zip.epub) return BookFormat.epub;
      if (!zip.isPictureCollection) {
        throw const ImportFailure(
          ImportErrorCode.emptyContent,
          '压缩包中没有可阅读的图片集',
        );
      }
      return request.$2;
    } finally {
      zip.close();
    }
  } on ImportFailure {
    rethrow;
  } on Object catch (error) {
    throw ImportFailure(ImportErrorCode.invalidContainer, '无法读取压缩包，$error');
  }
}
