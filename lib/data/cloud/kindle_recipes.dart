part of 'remote_kindle.dart';

/// 对应 tools/mobi_native/src/book_index.c 的 GTMOBI02。远端不能将
/// 未取得的记录交给本地 FILE*，只解读现成的偏移和替换表，不推断链接。
/// byteOffset 指向替换后的逻辑文档，rawOffset 是替换之前的原文坐标。
class _Patch {
  _Patch(this.byteOffset, this.rawOffset, this.removed, this.data);
  final int byteOffset, rawOffset, removed;
  final Uint8List data;
  int get end => byteOffset + data.length;
}

class _Entry {
  _Entry(this.uid, this.size, this.patches);
  final int uid, size;
  final List<_Patch> patches;

  int _next(int offset) {
    var low = 0, high = patches.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (patches[mid].end <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  int rawOffset(int offset) {
    final next = _next(offset);
    if (next < patches.length && patches[next].byteOffset <= offset) {
      return patches[next].rawOffset;
    }
    if (next == 0) return offset;
    final previous = patches[next - 1];
    return offset - previous.end + previous.rawOffset + previous.removed;
  }

  int byteOffset(int raw) {
    var low = 0, high = patches.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (patches[mid].rawOffset < raw) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == 0) return raw;
    final prior = patches[low - 1];
    return prior.end + math.max(0, raw - prior.rawOffset - prior.removed);
  }

  /// 同一段只读一遍。不为每个链接单独发请求，也不扫描此前章节的替换表。
  Future<Uint8List> read(
    Future<Uint8List> Function(int, int) range,
    int start,
    int length,
  ) async {
    final end = start + length;
    if (start < 0 ||
        length < 0 ||
        end > size ||
        length > EpubArchive.maxEntryBytes) {
      throw invalidKindle;
    }
    final lo = rawOffset(start);
    final input = await range(lo, rawOffset(end));
    if (patches.isEmpty) return input;
    final out = BytesBuilder(copy: false);
    var at = start;
    for (var i = _next(start); i < patches.length; i++) {
      final patch = patches[i];
      if (patch.byteOffset >= end) break;
      if (at < patch.byteOffset) {
        final raw = patch.rawOffset - lo;
        out.add(
          Uint8List.sublistView(input, raw - (patch.byteOffset - at), raw),
        );
      }
      out.add(
        Uint8List.sublistView(
          patch.data,
          math.max(0, at - patch.byteOffset),
          math.min(patch.data.length, end - patch.byteOffset),
        ),
      );
      at = patch.end;
    }
    if (at < end) {
      final first = rawOffset(at) - lo;
      out.add(Uint8List.sublistView(input, first, first + end - at));
    }
    return out.takeBytes();
  }
}

class _Recipes {
  _Recipes(Uint8List index) {
    final view = ByteData.sublistView(index);
    var cursor = 0;
    Uint8List bytes(int count) {
      final start = cursor;
      cursor += count;
      return Uint8List.sublistView(index, start, cursor);
    }

    int u32() {
      final result = view.getUint32(cursor, Endian.little);
      cursor += 4;
      return result;
    }

    if (ascii.decode(bytes(8)) != 'GTMOBD02') throw invalidKindle;
    final nativeLength = u32();
    if (ascii.decode(bytes(8)) != 'GTMOBI02') throw invalidKindle;
    u32(); // 索引临时输入的物理大小，网盘版本由 RangeFile 校验。
    recordCount = u32();
    firstText = u32();
    final count = u32();
    final version = u32();
    final entries = u32();
    if (count > 65535 || entries > 20000) throw invalidKindle;
    offsets = List.generate(count + 1, (_) => u32());
    var absolute = 0;
    for (var i = 0; i < entries; i++) {
      final kind = u32(), uid = u32();
      u32(); // 扩展名由 libmobi 决定，资源使用原记录号按需读取。
      final size = u32(), output = u32(), spans = u32(), edits = u32();
      bytes(spans * 8); // 顺序和 cloudPlan 共用 build_markup，无须重复存储。
      final patches = <_Patch>[];
      var delta = 0;
      for (var j = 0; j < edits; j++) {
        final offset = u32(), removed = u32(), data = bytes(u32());
        patches.add(_Patch(offset + delta, offset, removed, data));
        delta += data.length - removed;
      }
      if (output != size + delta) throw invalidKindle;
      if (kind == 0) {
        if (uid != parts.length) throw invalidKindle;
        bases.add(absolute);
        parts.add(_Entry(uid, output, patches));
        absolute += size;
      } else if (kind == 1) {
        flows[uid] = _Entry(uid, output, patches);
      } else if (kind == 2) {
        resources.add(uid);
      } else if (kind == 3) {
        bytes(size); // OPF、NCX 已由离线解析器读完。
      }
    }
    if (cursor != nativeLength + 12 || parts.isEmpty) throw invalidKindle;
    bases.add(absolute);
    final metadata =
        jsonDecode(utf8.decode(bytes(index.length - cursor))) as Map;
    final names = <String, String>{};
    for (final entry in (metadata['segments'] as Map).entries) {
      final row = entry.value as List;
      names[entry.key as String] = row.first as String;
      segments[entry.key as String] = row[1] as List;
    }
    rewriter = MobiRewriter(version >= 8, {
      for (final entry in (metadata['splits'] as Map).entries)
        entry.key as String: MobiSplit(
          (entry.value['paths'] as List).cast<String>(),
          (entry.value['anchors'] as Map).cast<String, String>(),
        ),
    }, names);
  }

  late final int recordCount, firstText;
  late final List<int> offsets;
  final parts = <_Entry>[];
  final bases = <int>[];
  final flows = <int, _Entry>{};
  final resources = <int>{};
  final segments = <String, List<dynamic>>{};
  late final MobiRewriter rewriter;

  _Entry part(String path) {
    final number = RegExp(r'^part(\d+)').firstMatch(path)?[1];
    if (number == null) throw invalidKindle;
    return parts[int.parse(number)];
  }

  int absolute(String path) {
    final entry = part(path);
    final base = bases[entry.uid];
    if (!isKindleContinuation(path)) return base;
    // 切分器先复制 head 和祖先容器，最后一个范围才是本段连续的正文。
    final body = segments[path]!.whereType<List>().last;
    return base + entry.rawOffset(body.first as int);
  }

  int htmlBytes(String path) {
    final recipe = segments[path];
    if (recipe == null) return part(path).size;
    var total = 0;
    for (final value in recipe) {
      total += value is String ? utf8.encode(value).length : value[1] as int;
    }
    return total;
  }

  Future<String> source(
    RemoteKindle book,
    String path,
    Set<String> markers, {
    bool links = false,
  }) async {
    final entry = part(path);
    Future<Uint8List> range(int start, int end) =>
        book._part(entry.uid, start, end);
    final result = BytesBuilder(copy: false);
    final positions = <int, String>{};
    Future<void> append(int offset, int count) async {
      for (final key in markers) {
        final at = int.parse(key.substring(4));
        final pos = entry.byteOffset(at - bases[entry.uid]) - offset;
        if (pos >= 0 && pos < count) positions[result.length + pos] = key;
      }
      result.add(await entry.read(range, offset, count));
    }

    final recipe = segments[path];
    if (recipe == null) {
      await append(0, entry.size);
    } else {
      for (final part in recipe) {
        if (part is String) {
          result.add(utf8.encode(part));
        } else {
          await append(part[0] as int, part[1] as int);
        }
      }
    }
    final bytes = result.takeBytes();
    var text = utf8.decode(bytes);
    // 索引完成前已在屏幕上的链接仍带 pos- 原书偏移。把它映射到同一份
    // 原生重写后的正文中，无须读取旧章节或为此重新生成整本目录。
    for (final at in positions.keys.toList()..sort((a, b) => b.compareTo(a))) {
      var offset = at;
      while (offset > 0 && (bytes[offset] & 0xc0) == 0x80) {
        offset--;
      }
      final prefix = utf8.decode(Uint8List.sublistView(bytes, 0, offset));
      final tag = prefix.lastIndexOf('<');
      final point = tag > prefix.lastIndexOf('>') ? tag : prefix.length;
      final name = positions[at];
      text = text.replaceRange(
        point,
        point,
        links ? '<a id="$name"></a>' : '<!--gt-point:$name-->',
      );
    }
    return rewriter.rewrite(text, path);
  }

  Future<Uint8List> flow(RemoteKindle book, _Entry entry) {
    final from = book._flows[entry.uid].$1;
    return entry.read(
      (start, end) => book._read(from + start, end - start),
      0,
      entry.size,
    );
  }

  Future<String?> stylesheet(RemoteKindle book, String path) async {
    final number = RegExp(r'^flow(\d+)\.css$').firstMatch(path)?[1];
    if (number == null) return null;
    final entry = flows[int.parse(number)];
    if (entry == null || entry.size > 4 * 1024 * 1024) return null;
    final bytes = await flow(book, entry);
    return rewriter.rewrite(utf8.decode(bytes), path);
  }
}
