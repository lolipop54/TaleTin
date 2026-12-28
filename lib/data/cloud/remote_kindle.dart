import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart';
import 'package:html/dom.dart' show Document, Element, Node;
import 'package:html/parser.dart' as html;
import 'package:mobi_native/mobi_native.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/book_document.dart';
import '../../core/io/source_fingerprint.dart';
import '../../core/io/source_digest.dart';
import '../services/book_source_path.dart';
import '../../domain/models/book.dart';
import '../../domain/models/locator.dart';
import '../../domain/services/book_parser.dart';
import '../../domain/services/chapter_sections.dart';
import '../../domain/services/toc_entry_index.dart';
import '../../engine/normalization/source_position_matcher.dart';
import '../../engine/normalization/locator_mapper.dart' show LocatorMapper;
import '../../engine/parsers/mobi/mobi_source.dart';
import '../../engine/parsers/mobi/mobi_splitter.dart';
import '../../engine/parsers/mobi/mobi_rewriter.dart';
import '../../engine/parsers/epub/epub_archive.dart';
import '../../engine/parsers/epub/epub_parser.dart';
import '../../engine/parsers/epub/publication_spread_chapters.dart';
import '../../engine/parsers/epub/publication_section_slices.dart';
import '../../engine/parsers/epub/publication_section_store.dart';
import '../../engine/parsers/epub/publication_svg.dart';
import 'remote_archive.dart';
import '../../core/diagnostics/cloud_opening_trace.dart';
import '../../engine/parsers/epub/image_sniff.dart';
import '../../engine/parsers/epub/epub_package.dart';
import '../../engine/parsers/epub/xhtml_blocks.dart';
import '../../engine/parsers/mobi/kindle_media.dart';
import '../../engine/parsers/mobi/mobi_picture_ranges.dart';
import '../../domain/services/publication_file.dart';
import '../../domain/services/content_session.dart';
import '../../engine/parsers/epub/prepared_publication.dart';
import 'publication_anchor_index.dart';
import 'webdav.dart';

part 'kindle_navigation.dart';
part 'kindle_fonts.dart';
part 'kindle_index.dart';
part 'kindle_recipes.dart';
part 'kindle_body.dart';

// 书内记录和索引异常不能用来推断网盘版本变化。
const invalidKindle = CloudError('MOBI／AZW3 文件不完整或格式异常，无法读取');

typedef _Span = (int, int);

/// PDB 偏移只存在本次会话。给 libmobi 一份仅保留结构记录的小目录，未读记录
/// 只占一个占位字节，原文始终从原始 PDB 偏移读取，不创建等长的稀疏大文件。
class _Directory {
  _Directory(this.file);
  final PublicationFile file;
  bool fixedLayout = false;
  // EXTH 122 是 Kindle 的 fixed-layout 声明，双版本以选中的 KF8 头为准。
  bool? _fixed(ByteData h) {
    if (h.lengthInBytes < 24 || h.getUint32(16) != 0x4d4f4249) return null;
    final ex = 16 + h.getUint32(20);
    if (ex + 12 > h.lengthInBytes || h.getUint32(ex) != 0x45585448) return null;
    var pos = ex + 12;
    for (
      var i = 0;
      i < h.getUint32(ex + 8) && pos + 8 <= h.lengthInBytes;
      i++
    ) {
      final len = h.getUint32(pos + 4);
      if (len < 8 || pos + len > h.lengthInBytes) break;
      if (h.getUint32(pos) == 122) {
        final data = h.buffer.asUint8List(h.offsetInBytes + pos + 8, len - 8);
        return ascii.decode(data, allowInvalid: true).trim().toLowerCase() ==
            'true';
      }
      pos += len;
    }
    return null;
  }

  final offsets = <int>[];
  final _metadata = <int, Uint8List>{};
  int _size = 0;
  int recordSize = 4096;
  int? coverOffset;
  bool variableRecords = false;
  int get count => offsets.length - 1;
  Future<Uint8List> record(int i) {
    if (i < 0 || i >= count || offsets[i + 1] - offsets[i] > 50 * 1024 * 1024) {
      throw invalidKindle;
    }
    return file.read(offsets[i], offsets[i + 1] - offsets[i]);
  }

  Future<Uint8List> _keep(int i) async {
    final cached = _metadata[i];
    if (cached != null) return cached;
    final b = await record(i);
    _size += b.length;
    if (_size > 64 * 1024 * 1024) throw const CloudError('Kindle 索引过大');
    return _metadata[i] = b;
  }

  Future<void> _index(int first) async {
    if (first >= count) return;
    final bytes = await _keep(first);
    final h = ByteData.sublistView(bytes);
    if (bytes.length < 56 || h.getUint32(0) != 0x494e4458) throw invalidKindle;
    final size = h.getUint32(24) + h.getUint32(52);
    if (size > 20015 || first + size >= count) throw invalidKindle;
    for (var i = 1; i <= size; i++) {
      await _keep(first + i);
    }
  }

  Future<DirectMobi> open(Directory folder, {bool navigation = false}) async {
    if (file.length < 78) throw invalidKindle;
    final header = ByteData.sublistView(await file.read(0, 78));
    final n = header.getUint16(76);
    if (n < 2 || 78 + n * 8 > file.length) throw invalidKindle;
    final directory = await file.read(0, 78 + n * 8);
    final view = ByteData.sublistView(directory);
    for (var i = 0; i < n; i++) {
      final offset = view.getUint32(78 + i * 8);
      if (offset < (i == 0 ? directory.length : offsets.last) ||
          offset > file.length) {
        throw invalidKindle;
      }
      offsets.add(offset);
    }
    offsets.add(file.length);
    var base = 0;
    var h = ByteData.sublistView(await _keep(0));
    if (h.lengthInBytes < 16) throw invalidKindle;
    // 双版本书的 EXTH 121 指向 KF8 头。与本地加载器一样先核对 BOUNDARY。
    if (h.lengthInBytes >= 132 && h.getUint32(16) == 0x4d4f4249) {
      final ex = 16 + h.getUint32(20);
      if (ex + 12 <= h.lengthInBytes && h.getUint32(ex) == 0x45585448) {
        var pos = ex + 12;
        for (
          var j = 0;
          j < h.getUint32(ex + 8) && pos + 8 <= h.lengthInBytes;
          j++
        ) {
          final length = h.getUint32(pos + 4);
          if (length < 8 || pos + length > h.lengthInBytes) break;
          if (h.getUint32(pos) == 201 && length == 12) {
            coverOffset = h.getUint32(pos + 8);
          }
          if (h.getUint32(pos) == 121 && length == 12) {
            final k = h.getUint32(pos + 8);
            if (k > 1 &&
                k < n &&
                offsets[k] - offsets[k - 1] >= 8 &&
                ascii.decode(
                      await file.read(offsets[k - 1], 8),
                      allowInvalid: true,
                    ) ==
                    'BOUNDARY') {
              await _keep(k - 1);
              base = k;
            }
          }
          pos += length;
        }
      }
    }
    final firstLayout = _fixed(h);
    if (base != 0) h = ByteData.sublistView(await _keep(base));
    fixedLayout = _fixed(h) ?? firstLayout ?? false;
    if (h.lengthInBytes < 16 || h.getUint16(12) != 0) {
      throw const CloudError('无法读取加密或损坏的 Kindle 文件');
    }
    recordSize = h.getUint16(10);
    if (recordSize == 0) recordSize = 4096;
    // libmobi 打开 HUFF 文档时就需要字典，目录会话也共用这些已读取的记录。
    if (h.getUint16(0) == 1) await _keep(base + 1);
    if (h.getUint16(0) == 17480) {
      if (h.lengthInBytes < 120) throw invalidKindle;
      variableRecords = true;
      final first = base + h.getUint32(112), records = h.getUint32(116);
      if (first + records > n) throw invalidKindle;
      for (var i = 0; i < records; i++) {
        await _keep(first + i);
      }
    }
    if (navigation) {
      if (h.lengthInBytes >= 248 && h.getUint32(244) > 0) {
        await _index(base + h.getUint32(244));
      }
    } else {
      if (h.lengthInBytes >= 256 &&
          h.getUint32(36) >= 8 &&
          h.getUint32(16) == 0x4d4f4249) {
        await _index(base + h.getUint32(248));
        await _index(base + h.getUint32(252));
        final fdst = base + h.getUint32(192);
        if (h.getUint32(196) > 1 && fdst < n) await _keep(fdst);
      }
    }
    final buffer = BytesBuilder(copy: false);
    var offset = directory.length + 2;
    final empty = Uint8List(1);
    for (var i = 0; i < n; i++) {
      view.setUint32(78 + i * 8, offset);
      final data = _metadata[i] ?? empty;
      buffer.add(data);
      offset += data.length;
    }
    final path = p.join(
      folder.path,
      navigation ? 'navigation.idx' : 'kindle.idx',
    );
    final out = File(path).openWrite();
    out.add(directory);
    out.add([0, 0]);
    out.add(buffer.takeBytes());
    await out.close();
    _metadata.clear();
    return DirectMobi(path);
  }
}

class RemoteKindle {
  RemoteKindle._(this._source, this.native, this.folder);
  final _Directory _source;
  final DirectMobi native;
  final Directory folder;
  final _parts = <List<_Span>>[];
  final _flows = <_Span>[];
  final _segments = <(int, int, int)>[];
  final _starts = <int>[];
  final _pictureParts = <int>{};
  late final Uint32List _fragments;
  final _anchors = <int, Set<int>>{};
  final _actualStarts = <int, int>{};
  final _boundaries = <int, MobiPreviewBoundary>{};
  final _positions = PublicationAnchorIndex();
  List<TocNode>? _directory;
  void Function(List<TocNode>)? onDirectoryAdjusted;
  final _records = <int, Future<Uint8List>>{};
  final _assets = <int, Future<ResolvedImage>>{};
  final _resolving = <(bool, int), Future<ChapterContent>>{};
  final _titles = <int, String>{};
  Future<List<TocNode>>? _toc;
  final _paths = <String, String>{};
  bool _closed = false;
  _KindleIndex? _index;
  List<Chapter>? _compatible;
  int get oldCount => _segments.length;
  int get count => _index?.chapters.length ?? _segments.length;
  bool isPicturePage(int i) =>
      _source.fixedLayout ||
      (_index == null && _pictureParts.contains(_segments[i].$1));
  int progressWeight(int i) {
    if (indexedChapters case final chapters?) return chapters[i].textLength;
    if (isPicturePage(i)) return 1;
    final (_, start, end) = _segments[i];
    return end - start;
  }

  String title(int i) =>
      indexedChapters?[i].title ?? _titles[i] ?? '第 ${i + 1} 节';
  String chapterId(int i) => _index?.chapters[i].id ?? 'kindle-$i';
  String href(int i) => _index?.chapters[i].href ?? 'k$i.html';
  String resolve(String key) => _paths[key] ?? '';

  static Future<RemoteKindle> open(
    PublicationFile file,
    Directory folder,
  ) async {
    final source = _Directory(file);
    final book = RemoteKindle._(source, await source.open(folder), folder);
    try {
      final plan = book.native.cloudPlan();
      CloudOpeningTrace.mark('kindle-parts', plan[1], book.native.version);
      var cursor = 2;
      _Span span() => (plan[cursor++], plan[cursor++]);
      for (var i = 0; i < plan[0]; i++) {
        book._flows.add(span());
      }
      var absolute = 0;
      for (var i = 0; i < plan[1]; i++) {
        final count = plan[cursor++];
        final spans = List.generate(count, (_) => span());
        book._parts.add(spans);
        final size = spans.fold<int>(0, (sum, s) => sum + s.$2);
        // 只取短的单文件图文流，不能为了找图把多章文字书从头读到尾。
        if (plan[1] <= 3 &&
            size > 0 &&
            size <= 512 * 1024 &&
            file.length > size * 8) {
          final ranges = mobiPictureRanges(await book._part(i, 0, size));
          CloudOpeningTrace.mark('kindle-pages', ranges.length, size);
          if (ranges.isNotEmpty) {
            book._pictureParts.add(i);
            for (final (j, start) in ranges.indexed) {
              book._starts.add(absolute + start);
              book._segments.add((
                i,
                start,
                j + 1 < ranges.length ? ranges[j + 1] : size,
              ));
            }
            absolute += size;
            continue;
          }
        }
        // 旧 MOBI 通常只有一个 HTML 流，长流在标签边界拆分，避免整本解压。
        final step = source.fixedLayout && size > 0
            ? size
            : size <= 65536
            ? 65536
            : 32768;
        for (var start = 0; start < size; start += step) {
          book._starts.add(absolute + start);
          book._segments.add((i, start, math.min(start + step, size)));
        }
        absolute += size;
      }
      book._fragments = Uint32List.fromList(plan.sublist(cursor));
      return book;
    } catch (_) {
      book.close();
      rethrow;
    }
  }

  Future<Uint8List> _record(int index) async {
    final n = native.firstTextRecord + index;
    final bytes = await _source.record(n);
    if (_closed) throw const CloudError('书籍已关闭');
    return native.decodeRemoteRecord(n, bytes);
  }

  Future<Uint8List> _decoded(int i) async {
    if (_closed) throw const CloudError('书籍已关闭');
    if (i < 0 || i >= native.textRecordCount) throw invalidKindle;
    final future = _records.remove(i) ?? _record(i);
    _records[i] = future;
    if (_records.length > 48) _records.remove(_records.keys.first);
    try {
      return await future;
    } catch (_) {
      if (identical(_records[i], future)) _records.remove(i);
      rethrow;
    }
  }

  // HUFF/CDIC 记录的 4096 是上限。实际解码长度不等长，从首尾两端按需
  // 建立边界。尾部的 CSS 可以从 FDST 的结束位置倒推，无需先解压前面整本。
  late final _offsets = List<int>.filled(native.textRecordCount + 1, -1)
    ..[0] = 0
    ..[native.textRecordCount] = _flows.last.$1 + _flows.last.$2;
  int _head = 0;
  late int _tail = native.textRecordCount;
  Future<(int, int)> _locate(int offset) async {
    final positions = _offsets;
    if (offset < 0 || offset >= positions.last) throw invalidKindle;
    while (offset >= positions[_head] && offset < positions[_tail]) {
      final forward = offset - positions[_head] <= positions[_tail] - offset;
      final i = forward ? _head : _tail - 1;
      final size = (await _decoded(i)).length;
      // 预读可能同时到达这个边界，按记录编号推进一次。
      if (forward && i == _head) {
        positions[i + 1] = positions[i] + size;
        _head++;
      } else if (!forward && i + 1 == _tail) {
        positions[i] = positions[i + 1] - size;
        _tail--;
      }
    }
    final inHead = offset < positions[_head];
    var lo = inHead ? 0 : _tail;
    var hi = inHead ? _head : positions.length - 1;
    while (lo + 1 < hi) {
      final mid = (lo + hi) ~/ 2;
      if (positions[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return (lo, offset - positions[lo]);
  }

  Future<Uint8List> _read(int offset, int length) async {
    if (length == 0) return Uint8List(0);
    final result = BytesBuilder(copy: false);
    final size = _source.recordSize;
    var (first, from) = _source.variableRecords
        ? await _locate(offset)
        : (offset ~/ size, offset % size);
    for (var i = first; result.length < length; i++) {
      final bytes = await _decoded(i);
      if (from > bytes.length) throw invalidKindle;
      final take = math.min(bytes.length - from, length - result.length);
      result.add(Uint8List.sublistView(bytes, from, from + take));
      from = 0;
    }
    return result.takeBytes();
  }

  Future<Uint8List> _part(int part, int start, int end) async {
    final out = BytesBuilder(copy: false);
    var at = 0;
    for (final (offset, size) in _parts[part]) {
      final lo = math.max(start - at, 0), hi = math.min(end - at, size);
      if (hi > lo) out.add(await _read(offset + lo, hi - lo));
      at += size;
      if (at >= end) break;
    }
    return out.takeBytes();
  }

  Future<int> _cut(int part, int at) async {
    if (at == 0 || _pictureParts.contains(part)) return at;
    final from = math.max(0, at - 4096);
    final bytes = await _part(part, from, at + 1);
    for (var i = bytes.length - 2; i >= 0; i--) {
      if (bytes[i] == 62) return from + i + 1;
    }
    var i = bytes.length - 1;
    while (i > 0 && (bytes[i] & 0xc0) == 0x80) {
      i--;
    }
    return from + i;
  }

  Future<ResolvedImage> _image(int number) async {
    final data = await _source.record(native.firstResourceRecord + number - 1);
    final dim = sniffImageSize(data);
    final key = 'res/k$number.jpg';
    final path = p.join(folder.path, 'k$number.jpg');
    await File(path).writeAsBytes(data);
    _paths[key] = path;
    return ResolvedImage(
      resourcePath: key,
      width: dim.width,
      height: dim.height,
    );
  }

  int? ordinal(String path) {
    if (_index?.byPath[path] case final i?) return i;
    final m = RegExp(r'^k(\d+)\.html$').firstMatch(path);
    final i = m == null ? null : int.tryParse(m[1]!);
    if (i == null || i >= _segments.length) return null;
    return _index?.segmentAt(_actualStarts[i] ?? _starts[i]) ?? i;
  }

  Future<Uint8List?> cover() async {
    final offset = _source.coverOffset;
    if (offset == null) return null;
    final index = native.firstResourceRecord + offset;
    if (index < 0 || index >= _source.count) return null;
    return _source.record(index);
  }

  int _segmentAt(int at) {
    var low = 0, high = _segments.length;
    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;
      if (_starts[mid] <= at) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final next = _actualStarts[low + 1];
    return next != null && at >= next ? low + 1 : low;
  }

  static final _pos = RegExp(
    r'^kindle:pos:fid:([0-9a-v]+):off:([0-9a-v]+)',
    caseSensitive: false,
  );

  // 正文链接先记文件中的字节偏移。只在点击时检查分段边界，不提前读取目标章节。
  void _links(List<Element> links) {
    for (final a in links) {
      final m = _pos.firstMatch(a.attributes['href'] ?? '');
      var offset = int.tryParse(a.attributes['filepos'] ?? '');
      if (m != null) {
        final fid = int.tryParse(m[1]!, radix: 32);
        final delta = int.tryParse(m[2]!, radix: 32);
        if (fid == null || delta == null || fid >= _fragments.length) continue;
        offset = _fragments[fid] + delta;
      }
      if (offset == null || offset < 0 || count == 0) continue;
      final index = _segmentAt(offset);
      a.attributes['href'] = 'k$index.html#pos-$offset';
    }
  }

  Future<String> target(String path, String fragment) async {
    if (_index case final index?) return _indexedTarget(index, path, fragment);
    final match = RegExp(r'^pos-(\d+)$').firstMatch(fragment);
    if (match == null || ordinal(path) == null) return path;
    final at = int.tryParse(match[1]!);
    if (at == null || at >= _flows.first.$2) return path;
    var i = _segmentAt(at);
    final (part, start, end) = _segments[i];
    final relative = at - _starts[i] + start;
    if (i + 1 < _segments.length &&
        _segments[i + 1].$1 == part &&
        relative >= end - 4096) {
      final next =
          _actualStarts[i + 1] ?? _starts[i] - start + await _cut(part, end);
      _rememberStart(i + 1, next);
      if (at >= _actualStarts[i + 1]!) i++;
    }
    (_anchors[i] ??= <int>{}).add(at);
    return 'k$i.html';
  }

  Future<String> document(int i) async {
    if (_index case final index?) return _indexedSource(index, i);
    return (await _markup(i, anchors: true)).document.outerHtml;
  }

  String get encoding => native.encoding == 1252 ? 'windows-1252' : 'UTF-8';
  Future<
    ({
      Document document,
      List<Element> pictures,
      List<Element> sheets,
      List<Element> styles,
    })
  >
  _markup(int i, {bool anchors = false, Set<String>? markers}) async {
    final bytes = await _window(i);
    String decode(Uint8List data) =>
        decodeNativeText(data, encoding, stripBom: true);
    var source = decode(bytes);
    // 网页链接仍需要 id，正文转换只插入不参与样式匹配的注释。
    if (anchors || markers != null) {
      final points = (_anchors[i] ?? <int>{}).toList()
        ..sort((a, b) => b.compareTo(a));
      for (final at in points) {
        var offset = at - _actualStarts[i]!;
        if (offset < 0 || offset >= bytes.length) continue;
        while (offset > 0 && (bytes[offset] & 0xc0) == 0x80) {
          offset--;
        }
        final prefix = decode(Uint8List.sublistView(bytes, 0, offset));
        final tag = prefix.lastIndexOf('<');
        final pos = tag > prefix.lastIndexOf('>') ? tag : prefix.length;
        markers?.add('pos-$at');
        source = source.replaceRange(
          pos,
          pos,
          anchors ? '<a id="pos-$at"></a>' : '<!--gt-point:pos-$at-->',
        );
      }
    }
    source =
        '${_boundaries[i]?.opening ?? ''}$source${_boundaries[i + 1]?.closing ?? ''}';
    // HTML5 解析器不认识 MOBI 的空分页标记。显式闭合，避免长流的后续页面层层嵌套。
    source = source.replaceAllMapped(
      RegExp(r'<mbp:pagebreak\b([^>]*)/\s*>', caseSensitive: false),
      (m) => '<mbp:pagebreak${m[1]}></mbp:pagebreak>',
    );
    final doc = html.parse(source);
    // 首屏和临时预读只遍历一次。按文档顺序收集，保持同名样式和插图的处理顺序。
    final links = <Element>[], pictures = <Element>[];
    final sheets = <Element>[], styles = <Element>[];
    final pending = <Node>[doc];
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (node is Element) {
        switch (node.localName) {
          case 'a':
            if (node.attributes.containsKey('href') ||
                node.attributes.containsKey('filepos')) {
              links.add(node);
            }
          case 'img' || 'image':
            pictures.add(node);
          case 'link':
            if (node.attributes.containsKey('href')) sheets.add(node);
          case 'style':
            styles.add(node);
        }
      }
      final children = node.nodes;
      for (var j = children.length - 1; j >= 0; j--) {
        final child = children[j];
        if (child is Element) pending.add(child);
      }
    }
    _links(links);
    return (document: doc, pictures: pictures, sheets: sheets, styles: styles);
  }

  Future<ChapterContent> chapter(int i) {
    if (_index case final index?) return _indexedChapter(index, i);
    return _preview(i);
  }

  // 扫描交接前发出的朗读、搜索及正文请求继续使用捕获时的坐标。
  Future<ChapterContent> readChapter(Chapter c) async {
    final old = KindleBody._older.firstMatch(c.id);
    if (old != null) {
      final i = int.parse(old[1]!);
      if (i < oldCount) return _preview(i);
    }
    final current = _index?.byId[c.id];
    if (current == null) throw const CloudError('原文位置暂时不可用');
    return chapter(current);
  }

  Future<ChapterContent> _preview(int i, {bool measuring = false}) async {
    final markers = <String>{};
    final markup = await _markup(i, markers: markers);
    final images = <String, ResolvedImage>{};
    if (CloudOpeningTrace.enabled) {
      CloudOpeningTrace.mark('kindle-images', i, markup.pictures.length);
    }
    for (final node in markup.pictures) {
      final src =
          node.attributes['src'] ??
          node.attributes['xlink:href'] ??
          node.attributes['href'] ??
          '';
      final match = RegExp(
        r'^kindle:embed:([a-v0-9]+)',
        caseSensitive: false,
      ).firstMatch(src);
      final n = match != null
          ? int.tryParse(match[1]!, radix: 32)
          : int.tryParse(node.attributes['recindex'] ?? '');
      if (n == null ||
          n <= 0 ||
          native.firstResourceRecord + n > _source.count) {
        continue;
      }
      final key = 'k$n.jpg';
      node.attributes[node.localName == 'image' ? 'href' : 'src'] = key;
      if (measuring) {
        images[key] = ResolvedImage(
          resourcePath: 'res/$key',
          width: -1,
          height: -1,
        );
        continue;
      }
      try {
        images[key] = await (_assets[n] ??= _image(n));
      } catch (_) {
        _assets.remove(n);
        rethrow;
      }
    }
    final css = <String, String>{};
    for (final node in markup.sheets) {
      final match = RegExp(
        r'^kindle:flow:([a-v0-9]+)',
        caseSensitive: false,
      ).firstMatch(node.attributes['href']!);
      final n = match == null ? null : int.tryParse(match[1]!, radix: 32);
      if (n == null || n <= 0 || n >= _flows.length) continue;
      final (at, len) = _flows[n];
      if (len > 4 * 1024 * 1024) continue;
      final key = 'style$n.css';
      node.attributes['href'] = key;
      css[key] = kindleMedia(
        _fontUrls(
          decodeNativeText(await _read(at, len), encoding, stripBom: true),
        ),
        kf8: true,
        stylesheet: true,
      );
    }
    for (final element in markup.styles) {
      element.text = _fontUrls(element.text);
    }
    final sourceText = kindleMedia(
      markup.document.outerHtml,
      kf8: native.version >= 8,
    );
    final result = await preparedPublicationChapter(
      source: sourceText,
      images: images,
      css: css,
      path: 'k$i.html',
      chapterId: 'kindle-$i',
      fixedLayout:
          _source.fixedLayout || _pictureParts.contains(_segments[i].$1),
      continuation: _segments[i].$2 > 0,
      legacyMobi: native.version < 8,
      markers: markers,
    );
    _positions.record(i, markers, result.anchors);
    if (result.title?.isNotEmpty == true) _titles[i] = result.title!;
    return result.content;
  }

  void close() {
    _closed = true;
    native.close();
  }
}
