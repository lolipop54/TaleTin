import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show InputMemoryStream, getCrc32;
import 'package:direct_read_rust/direct_read_rust.dart';

import '../../engine/parsers/epub/epub_archive.dart';
import '../../engine/parsers/image_archive/image_archive_entries.dart';
import '../../domain/services/publication_file.dart';
import 'cloud_read_cache.dart';
import 'remote_file.dart';

/// 相同账号、路径和版本才共享已完成的读取，关闭连接不会把失败请求交给下次开书。
class RemoteBlockCache {
  final _data = <(String, int), Uint8List>{};
  final _owners = <(String, int), String>{};
  void forget(String book) {
    for (final key
        in _owners.keys.where((key) => _owners[key] == book).toList()) {
      _owners.remove(key);
      _size -= _data.remove(key)?.length ?? 0;
    }
  }

  int _size = 0;
  Uint8List? get(String key, int offset) {
    final value = _data.remove((key, offset));
    if (value != null) _data[(key, offset)] = value;
    return value;
  }

  void put(String key, int offset, Uint8List bytes, {String? book}) {
    if (book != null) _owners[(key, offset)] = book;
    final old = _data.remove((key, offset));
    _size += bytes.length - (old?.length ?? 0);
    _data[(key, offset)] = bytes;
    while (_size > 16 * 1024 * 1024) {
      _owners.remove(_data.keys.first);
      _size -= _data.remove(_data.keys.first)!.length;
    }
  }

  void clear() {
    _data.clear();
    _owners.clear();
    _size = 0;
  }
}

/// 一个连续请求可以覆盖多个块。各使用者只取消自己的等待，已排队的请求可升为当前页。
class _RangeBatch {
  _RangeBatch(
    this.start,
    this.end,
    this.key,
    this.priority,
    ReadCancellation? cancel,
  ) {
    waiters.add(cancel);
  }
  final int start, end;
  final String? key;
  final waiters = <ReadCancellation?>{};
  ReadPriority priority;
  final done = Completer<Uint8List>();
}

/// 对齐小请求，合并并发中的相同块。缓存只属于本次打开的文件版本。
class RangeFile extends PublicationFile {
  RangeFile(
    this.client,
    this.entry, {
    this.chunk = block,
    this.cache,
    this.disk,
    this.verifiedClient,
    this.highLatency = false,
  });
  final CloudReadCache? disk;
  @override
  final bool highLatency;
  final RemoteBlockCache? cache;
  @override
  final int chunk;
  final FutureOr<RemoteClient> client;
  final Future<RemoteClient> Function()? verifiedClient;
  FutureOr<RemoteClient> get _network => verifiedClient?.call() ?? client;
  String? cacheKey;
  final RemoteEntry entry;
  @override
  int get length => entry.size ?? 0;
  @override
  Object get version => cacheKey ?? entry;
  final _ready = <int>{};
  @override
  bool available(int offset, int count) {
    if (released ||
        offset < 0 ||
        count < 0 ||
        offset + count > length ||
        failure == changedFile) {
      return false;
    }
    for (
      var i = offset ~/ chunk * chunk;
      count > 0 && i < offset + count;
      i += chunk
    ) {
      if (!_ready.contains(i)) return false;
    }
    return true;
  }

  static const block = 256 * 1024;
  final _blocks = <int, Future<Uint8List>>{};
  Object? failure;

  // 解析一页可能越过许多 await 和多级容器。范围请求继承这次预读的优先级，
  // 不把调度参数传入 XHTML 或排版代码。已在内存的块完全不经过队列。
  static Future<T> adjacent<T>(Future<T> Function() action) =>
      withReadPriority(ReadPriority.adjacent, action);
  final _queued = <_RangeBatch>[];
  int _active = 0;

  void _pump() {
    while (_active < 4 && _queued.isNotEmpty) {
      var next = _queued.first;
      for (final b in _queued) {
        if (b.priority.index < next.priority.index) next = b;
      }
      // 给突然跳转/换向留出一个 HTTP 连接，不将读者排到整批预取之后。
      if (_active >= 3 && next.priority != ReadPriority.visible) return;
      _queued.remove(next);
      if (released || next.waiters.every((w) => w?.cancelled == true)) {
        next.done.completeError(const ReadCancelled());
        continue;
      }
      if (failure == changedFile) {
        next.done.completeError(changedFile);
        continue;
      }
      _active++;
      next.done.complete(
        withReadPriority(
          next.priority,
          () => _fetch(next.start, next.end - next.start, next.key),
        ).whenComplete(() {
          _active--;
          _pump();
        }),
      );
    }
  }

  // 先找出已读过的区间，仅向网盘请求连续缺口。校验版本与读本机缓存可以同时进行。
  Future<Uint8List> _fetch(int start, int length, String? key) async {
    if (key == null || disk == null) {
      return (await _network).read(entry, start, length);
    }
    final parts = await Future.wait([
      for (int i = 0; i < length; i += chunk)
        disk!.read(key, start + i, math.min(chunk, length - i)),
    ]);
    final out = Uint8List(length);
    for (int i = 0; i < parts.length;) {
      final part = parts[i];
      if (part != null) {
        out.setAll(i * chunk, part);
        i++;
        continue;
      }
      final first = i * chunk;
      while (i < parts.length && parts[i] == null) {
        i++;
      }
      final end = math.min(length, i * chunk);
      final fresh = await (await _network).read(
        entry,
        start + first,
        end - first,
      );
      out.setAll(first, fresh);
      for (int pos = first; pos < end; pos += chunk) {
        disk!.put(
          key,
          start + pos,
          Uint8List.sublistView(out, pos, math.min(pos + chunk, end)),
        );
      }
    }
    return out;
  }

  @override
  Future<Uint8List> readExact(
    int offset,
    int count, {
    ReadPriority priority = ReadPriority.visible,
    ReadCancellation? cancel,
  }) async {
    if (priority == ReadPriority.visible) priority = currentReadPriority;
    if (offset < 0 || count < 0 || offset + count > length) throw changedFile;
    if (count == 0) return Uint8List(0);
    if (failure == changedFile) throw changedFile;
    final result = Uint8List(count);
    var filled = 0;
    while (filled < count) {
      if (released || cancel?.cancelled == true) throw const ReadCancelled();
      final pos = offset + filled;
      final start = pos ~/ chunk * chunk;
      // 一张大图可能跨好几个块。一次 Range 取连续缺口，拆为可复用的视图；
      // 有并发读者时仍然共享同一个请求，不重复拉取。
      final keyVersion = cacheKey;
      if (keyVersion != null && !_blocks.containsKey(start)) {
        final saved = cache?.get(keyVersion, start);
        if (saved != null) {
          _blocks[start] = Future.value(saved);
          _ready.add(start);
        }
      }
      if (!_blocks.containsKey(start)) {
        // MOBI/AZW3 的字典和结构索引往往排在文件尾。只在已经需要
        // 访问这段尾部时把相邻记录一次取回，不为纯正文额外读取尾部。
        final kindleTail =
            highLatency &&
            (entry.ext == '.mobi' || entry.ext == '.azw3') &&
            length >= 2 * 1024 * 1024 &&
            length - start <= 768 * 1024;
        final until = kindleTail ? length : offset + count;
        var end = start + chunk;
        while (end < until &&
            end + chunk - start <= 1024 * 1024 &&
            !_blocks.containsKey(end)) {
          end += chunk;
        }
        final job = _RangeBatch(
          start,
          math.min(end, length),
          keyVersion,
          priority,
          cancel,
        );
        final batch = job.done.future;
        _queued.add(job);
        for (var i = start; i < end; i += chunk) {
          final key = i, from = i - start;
          final part = batch.then(
            (bytes) => Uint8List.sublistView(
              bytes,
              from,
              math.min(from + chunk, bytes.length),
            ),
          );
          _blocks[key] = part;
          part.then<void>(
            (data) {
              if (identical(_blocks[key], part)) _ready.add(key);
              if (keyVersion != null && !released) {
                cache?.put(keyVersion, key, data, book: disk?.book);
              }
            },
            onError: (Object e) {
              if (identical(_blocks[key], part)) _blocks.remove(key);
              if (failure != changedFile) failure = e;
            },
          );
        }
      }
      if (_queued.isNotEmpty) {
        for (final job in _queued) {
          if (start >= job.start && start < job.end) {
            job.waiters.add(cancel);
            if (priority.index < job.priority.index) job.priority = priority;
            break;
          }
        }
        _pump();
      }
      final pending = _blocks.remove(start)!;
      _blocks[start] = pending;
      while (_blocks.length > 64 || _blocks.length * chunk > 16 * 1024 * 1024) {
        _ready.remove(_blocks.keys.first);
        _blocks.remove(_blocks.keys.first);
      }
      try {
        final bytes = await pending;
        if (failure == changedFile) throw changedFile;
        final available = math.min(
          count - filled,
          bytes.length - (pos - start),
        );
        if (available <= 0) throw const CloudError('读取不完整');
        result.setRange(filled, filled + available, bytes, pos - start);
        filled += available;
      } catch (e) {
        if (identical(_blocks[start], pending)) _blocks.remove(start);
        if (failure != changedFile) failure = e;
        rethrow;
      }
    }
    return result;
  }

  bool _pdfWarmed = false;
  Future<int> fillPdf(Uint8List output, int position, int count) {
    final request = fill(output, position, count);
    if (!_pdfWarmed &&
        highLatency &&
        length >= 2 * 1024 * 1024 &&
        length <= 4 * 1024 * 1024 &&
        position >= chunk &&
        position < length - chunk) {
      _pdfWarmed = true;
      const batch = 1024 * 1024;
      for (var at = chunk; at < length - chunk; at += batch) {
        prefetch(at, math.min(batch, length - chunk - at)).ignore();
      }
    }
    return request;
  }

  @override
  Future<void> release() {
    _blocks.clear();
    _ready.clear();
    for (final job in _queued) {
      job.done.completeError(const ReadCancelled());
    }
    _queued.clear();
    return super.release();
  }
}

class RemoteZip {
  RemoteZip._(this.file, this.index);
  final PublicationFile file;
  final PictureZipDirectory index;

  static Future<RemoteZip> open(
    PublicationFile file, {
    String extension = '',
  }) async {
    final length = file.length;
    // 普通 ZIP 的结尾没有长注释。只查最后一个块，遇到跨块注释再补齐。
    // 百度的首字节往往比传输几十 KiB 更慢。EPUB 末尾常连着章节和目录，
    // 图片包则只需要目录。小书仍按原来的最小范围读。
    final window = file.highLatency && length >= 1024 * 1024
        ? (extension == '.epub' ? 192 * 1024 : 32768)
        : 1;
    final last = (length - window) ~/ file.chunk * file.chunk;
    final endRequest = file.read(last, length - last);
    // EPUB 的容器声明通常在开头。和尾部目录并行取，解析时复用同一批分块。
    if (file.highLatency && extension == '.epub' && length >= 1024 * 1024) {
      file.read(0, 192 * 1024).ignore();
    }
    var tail = await endRequest;
    if (tail.length < 42 ||
        ByteData.sublistView(tail).getUint32(tail.length - 22, Endian.little) !=
            0x06054b50) {
      tail = await file.read(
        math.max(0, length - 65633),
        math.min(length, 65633),
      );
    }
    final data = ByteData.sublistView(tail);
    int u16(int i) => data.getUint16(i, Endian.little);
    int u32(int i) => data.getUint32(i, Endian.little);
    var end = tail.length - 22;
    while (end >= 0 &&
        (u32(end) != 0x06054b50 || end + 22 + u16(end + 20) != tail.length)) {
      end--;
    }
    if (end < 0 ||
        u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10)) {
      throw const CloudError('压缩包损坏或使用了分卷压缩');
    }
    var count = u16(end + 10), size = u32(end + 12), offset = u32(end + 16);
    var limit = length - tail.length + end;
    if (count == 65535 || size == 0xffffffff || offset == 0xffffffff) {
      if (end < 20 ||
          u32(end - 20) != 0x07064b50 ||
          u32(end - 16) != 0 ||
          u32(end - 4) != 1) {
        throw changedFile;
      }
      final start = data.getUint64(end - 12, Endian.little);
      if (start < 0 || start + 56 > limit - 20) throw changedFile;
      final record = ByteData.sublistView(await file.read(start, 56));
      if (record.getUint32(0, Endian.little) != 0x06064b50 ||
          record.getUint64(16, Endian.little) != 0) {
        throw changedFile;
      }
      count = record.getUint64(32, Endian.little);
      size = record.getUint64(40, Endian.little);
      offset = record.getUint64(48, Endian.little);
      limit = start;
    }
    if (count <= 0 ||
        count > EpubArchive.maxEntries ||
        size < 46 * count ||
        size > 32 * 1024 * 1024 ||
        offset < 0 ||
        offset + size > limit) {
      throw const CloudError('压缩包目录无效或过大');
    }
    final directory = await _parse(
      await file.read(offset, size),
      count,
      offset,
    );
    return RemoteZip._(file, directory);
  }

  static Future<PictureZipDirectory> _parse(
    Uint8List bytes,
    int count,
    int offset,
  ) => Isolate.run(
    () => PictureZipDirectory()..parseDirectory(bytes, count, offset),
  );

  Future<Uint8List> entry(String name) async {
    final data = await packed(name);
    return _decode(data);
  }

  // 扫描目录时整批送入同一个后台线程，避免每个小章节单独启动解压任务。
  Future<PackedPublicationEntry> packed(String name) async {
    final h = index.entry(name);
    final start = h.localHeaderOffset;
    // 容器声明、OPF、公共样式和小图通常相邻。首个请求合并附近依赖。
    final head =
        file.highLatency &&
        name == 'META-INF/container.xml' &&
        start < file.chunk &&
        file.length >= 1024 * 1024;
    final bytes = await file.read(
      start,
      math.min(
        math.max(30 + 4096 + h.compressedSize, head ? 192 * 1024 - start : 0),
        math.min(1024 * 1024 - start % file.chunk, file.length - start),
      ),
    );
    final pos = index.payloadOffset(name, h, InputMemoryStream(bytes));
    final begin = pos - start;
    final raw = begin + h.compressedSize <= bytes.length
        ? Uint8List.sublistView(bytes, begin, begin + h.compressedSize)
        : await file.read(pos, h.compressedSize);
    return PackedPublicationEntry(
      raw,
      h.compressionMethod,
      h.uncompressedSize,
      h.crc32,
    );
  }

  static Future<Uint8List> _decode(PackedPublicationEntry data) =>
      Isolate.run(data.decode);
}

class PackedPublicationEntry {
  PackedPublicationEntry(this.raw, this.method, this.length, this.crc);
  final Uint8List raw;
  final int method, length, crc;

  Uint8List decode() {
    var bytes = raw;
    if (method == 8) {
      final inflate = NativeInflater();
      try {
        bytes = inflate.decode(raw, length);
      } finally {
        inflate.close();
      }
    }
    if (bytes.length != length || getCrc32(bytes) != crc) {
      throw const CloudError('压缩条目校验失败');
    }
    return bytes;
  }
}
