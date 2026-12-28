import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart';
import 'package:path/path.dart' as p;

import '../../core/io/source_fingerprint.dart';

import '../../domain/models/book_document.dart';
import '../../domain/models/locator.dart';
import '../../domain/models/source_content_index.dart';
import '../../domain/models/source_position_preparation.dart';
import '../../domain/services/txt_chapter_sections.dart';
import '../../domain/use_cases/import_books.dart'
    show ImportBooksUseCase, TxtImportChoice;
import '../services/book_source_path.dart';
import '../../engine/parsers/txt/encoding_detector.dart';
import '../../engine/normalization/text_normalizer.dart';
import '../services/indexed_chapter_reader.dart';
import 'online_txt_index.dart';
import 'remote_archive.dart';
import 'remote_kindle.dart';
import 'webdav.dart';

/// 已有同版下载时，沿用用户在预览中明确选过的规则。默认选项不需要读清单。
Future<TxtImportChoice?> savedTextChoice(
  ({String directory, String file})? saved,
  int length,
) async {
  if (saved == null) return null;
  try {
    final content = p.join(saved.directory, 'content', '$kContentVersion');
    final options = File(p.join(content, 'txt.options'));
    if (!await options.exists()) return null;
    final choice = TxtImportChoice.fromJson(
      jsonDecode(await options.readAsString()),
    );
    if (choice.charset == null &&
        choice.chapterPattern == null &&
        !choice.forceSectionFallback) {
      return null;
    }
    final same = await Isolate.run(() {
      if (!p.equals(bookSourcePath(saved.directory, 'txt'), saved.file)) {
        return false;
      }
      final stat = File(saved.file).statSync();
      if (stat.size != length) return false;
      final doc = jsonDecode(
        File(p.join(content, 'manifest.json')).readAsStringSync(),
      );
      final index = doc['sourceIndex'];
      return index is Map &&
          index['format'] == 'txt' &&
          index['sourceBytes'] == length &&
          index['sourceStamp'] == sourceFingerprint(stat);
    });
    return same ? choice : null;
  } catch (_) {
    // 同版下载记录已不可用时，仍按远端原件识别。
    return null;
  }
}

/// 只保留同版本的范围索引。段落、建章、标题和本地文件使用相同的解析器。
class SessionText {
  SessionText(this.root);
  final Directory root;
  late final RangeFile file;
  late final EncodingGuess encoding;
  RemoteKindle? kindle;
  OnlineTxtIndex? index;
  OnlineTxtWorker? _worker;
  Future<void>? _scanning;
  bool _stopped = false;
  String? _pattern;
  bool _sections = false;
  void Function(double)? _progress;
  int get count => kindle?.count ?? index!.chapters.length;
  String name(int i) => kindle?.title(i) ?? index!.chapters[i].title;

  Future<void> open(
    RangeFile source, {
    String? pattern,
    String? charset,
    void Function(double)? onProgress,
    bool sections = false,
  }) async {
    file = source;
    if (source.entry.ext != '.txt') {
      kindle = await RemoteKindle.open(source, root);
      return;
    }
    _pattern = pattern;
    _progress = onProgress;
    _sections = sections;
    // 文件开头可能全是 ASCII，和导入取同一段样本；不会多取第二个网络块。
    final sample = await file.read(
      0,
      math.min(ImportBooksUseCase.headerBytes, file.length),
    );
    encoding = charset == null || charset.isEmpty
        ? detectEncoding(sample)
        : EncodingGuess(charset: charset, confident: true);
    final worker = OnlineTxtWorker();
    _worker = worker;
    _scanning = _run(worker, () {})..ignore();
    await worker.first;
  }

  void Function()? _publish;
  Future<void> startIndex(void Function() changed) async {
    if (_stopped || kindle != null || index?.complete == true) return;
    _publish = changed;
    var worker = _worker;
    if (worker == null) {
      worker = _worker = OnlineTxtWorker();
      worker.first.ignore();
      _scanning = _run(worker, changed);
    }
    worker.resume();
    await _scanning;
  }

  Future<void> _run(OnlineTxtWorker worker, void Function() initial) async {
    final key = file.cacheKey == null
        ? null
        : cloudKey(
            jsonEncode([
              'txt-reader-4',
              file.cacheKey,
              encoding.charset,
              txtHeadingRulesRevision,
              _pattern,
              _sections,
            ]),
          );
    try {
      final cached = key == null ? null : await file.disk?.read(key, -2);
      if (_stopped) {
        worker.close();
        return;
      }
      await worker.run(
        file: file,
        folder: root.path,
        charset: encoding.charset,
        pattern: _pattern,
        sections: _sections,
        cached: cached,
        onProgress: _progress,
        publish: (next, encoded) {
          if (_stopped) return;
          if (!next.complete &&
              (index?.source?.sourceBytes ?? 0) >= next.source!.sourceBytes) {
            return;
          }
          _retainPartialRange();
          index = next;
          if (encoded != null && key != null) file.disk?.put(key, -2, encoded);
          (_publish ?? initial)();
        },
      );
    } finally {
      if (identical(_worker, worker)) _worker = null;
    }
  }

  void stopIndex() {
    _stopped = true;
    _worker?.close();
  }

  // 旧页和在途朗读可能仍持有刚被替换的末章。只跟着该对象保留它的字节范围，
  // 不保留整份旧目录。读者交接后，旧对象和临时范围可一起回收。
  final _prior = Expando<SourceContentIndex>();
  void _retainPartialRange() {
    final previous = index;
    if (previous == null || previous.complete || previous.chapters.isEmpty) {
      return;
    }
    final source = previous.source!;
    for (final c
        in previous.confirmed ? [previous.chapters.last] : previous.chapters) {
      final sections = source.txtSectionStarts[c.id];
      _prior[c] = SourceContentIndex(
        format: source.format,
        sourceDigest: source.sourceDigest,
        charset: source.charset,
        sourceBytes: source.sourceBytes,
        chapters: {c.id: source.chapters[c.id]!},
        txtSectionStarts: {c.id: ?sections},
      );
    }
  }

  final _cache = <(String, int, int), Future<ChapterContent>>{};
  Future<ChapterContent> chapter(int ordinal) {
    if (kindle != null) return kindle!.chapter(ordinal);
    return read(index!.chapters[ordinal]);
  }

  Future<ChapterContent> read(Chapter chapter) =>
      _body(_prior[chapter] ?? index!.source!, chapter);
  Future<ChapterContent> _body(
    SourceContentIndex source,
    Chapter chapter, {
    int? section,
  }) {
    final range = source.chapters[chapter.id]!;
    final starts = section == null
        ? null
        : source.txtSectionStarts[chapter.id]!;
    final from = starts == null
        ? range.first as int
        : starts[section!].byteOffset;
    final end = starts == null || section! + 1 == starts.length
        ? range.last as int
        : starts[section + 1].byteOffset;
    final first = starts == null ? 0 : starts[section!].paragraph;
    final endText = starts == null || section! + 1 == starts.length
        ? chapter.textLength
        : starts[section + 1].textOffset;
    final length = endText - (starts == null ? 0 : starts[section!].textOffset);
    final key = (chapter.id, from, end);
    final existing = _cache.remove(key);
    if (existing != null) return _cache[key] = existing;
    final task = _readBlocks(source.charset, from, end, chapter, first, length);
    _cache[key] = task;
    task.then<void>(
      (_) {},
      onError: (Object e) {
        if (identical(_cache[key], task)) _cache.remove(key);
      },
    );
    if (_cache.length > 10) _cache.remove(_cache.keys.first);
    return task;
  }

  bool available(Chapter chapter) {
    final range = index?.source?.chapters[chapter.id];
    return range != null &&
        file.available(
          range.first as int,
          (range.last as int) - (range.first as int),
        );
  }

  Future<ChapterContent> _readBlocks(
    String charset,
    int start,
    int end,
    Chapter chapter,
    int first,
    int length,
  ) async {
    final scan = NativeTxtStream(charset: charset, offset: start);
    final paragraphs = <String>[];
    try {
      while (start < end) {
        final bytes = await file.read(start, math.min(131072, end - start));
        start += bytes.length;
        paragraphs.addAll(
          scan.feedParagraphRanges(
            bytes,
            isBlankLine: isBlankLine,
            finish: start == end,
            convert: (s, _) => s,
          ),
        );
        if (start < end) await Future<void>.delayed(Duration.zero);
      }
    } finally {
      scan.close();
    }
    return IndexedChapterReader.buildTxtContent(
      chapter,
      paragraphs,
      firstParagraph: first,
      expectedLength: length,
    );
  }

  TxtChapterSource? sections(Chapter chapter) {
    final idx = _prior[chapter] ?? index?.source;
    final starts = idx?.txtSectionStarts[chapter.id];
    if (idx == null || starts == null || starts.length < 2) return null;
    return TxtChapterSource(
      identity: '${file.version}:${chapter.id}:${chapter.textLength}',
      starts: starts,
      readSection: (i) => _body(idx, chapter, section: i),
    );
  }

  Map<String, List<TxtTocSection>> get tocSections => {
    for (final e in index!.source!.txtSectionStarts.entries)
      e.key: IndexedChapterReader.txtTocOfStarts(e.value),
  };

  // 唯一继续使用旧段号的地方是旧记录迁移。切点、空行和代理对沿用旧版算法。
  int get oldCount => _oldCount;
  static const step = 32 * 1024;
  final _cuts = <int, Future<int>>{};
  int get _oldCount => (file.length + step - 1) ~/ step;
  Future<int> _cut(int n) => _cuts.putIfAbsent(n, () async {
    if (n == 0) return encoding.bomLength;
    if (n == _oldCount) return file.length;
    final at = n * step;
    // 只在这一段末尾找换行，不能吞掉最后一个很短的分段。
    final from = at - 2048;
    final b = await file.read(from, 2048);
    final end = at - from;
    if (encoding.charset.startsWith('UTF-16')) {
      final endian = encoding.charset == 'UTF-16LE'
          ? Endian.little
          : Endian.big;
      final view = ByteData.sublistView(b);
      for (var i = end - 2; i >= 0; i -= 2) {
        if (view.getUint16(i, endian) == 10) return from + i + 2;
      }
      final previous = view.getUint16(end - 2, endian);
      return previous >= 0xd800 && previous <= 0xdbff ? at - 2 : at;
    }
    for (var i = end - 1; i >= 0; i--) {
      if (b[i] == 10) return from + i + 1;
    }
    if (encoding.charset == 'UTF-8') {
      // 从已取到的最后一个字节往前查首字节，不为边界后的一个字节多请求一块。
      var pos = end - 1;
      while (pos > 0 && (b[pos] & 0xc0) == 0x80) {
        pos--;
      }
      final head = b[pos];
      final width = head < 0xc0
          ? 1
          : head < 0xe0
          ? 2
          : head < 0xf0
          ? 3
          : 4;
      return pos + width > end ? from + pos : at;
    }
    // GB18030 无换行长段需要从已知字符边界出发，区分双字节与四字节。
    final start = await _cut(n - 1);
    final raw = await file.read(start, at - start + 1);
    var i = 0;
    while (i < raw.length - 1) {
      final len = raw[i] < 0x81 || raw[i] > 0xfe
          ? 1
          : raw[i + 1] >= 48 && raw[i + 1] <= 57
          ? 4
          : 2;
      if (i + len > raw.length - 1) break;
      i += len;
    }
    return start + i;
  });

  static final prefixId = RegExp(r'^range-(\d+)-(\d+)$');
  // 从旧位置冷开时先取所在段和两侧上下文。它只有原文坐标，不参与正式目录。
  // 后台索引到达该范围之前，保持刚交付的内容，避免页首反复退回书头。
  Future<bool> focusOn(Locator saved) async {
    if (_publish != null || index!.complete || _stopped) return false;
    final segment = int.tryParse(
      RegExp(r'^txt-(\d+)$').firstMatch(saved.chapterId)?[1] ?? '',
    );
    final range = prefixId.firstMatch(saved.chapterId);
    final int start, end;
    if (segment != null && segment > 1 && segment < _oldCount) {
      start = await _cut(segment - 1);
      end = await _cut(math.min(segment + 2, _oldCount));
    } else if (range != null) {
      start = int.parse(range[1]!);
      end = int.parse(range[2]!);
    } else {
      return false;
    }
    if (start >= end ||
        end > file.length ||
        end - start > 4 * step ||
        start < index!.source!.sourceBytes) {
      return false;
    }
    final lines = await _lines(start, end);
    if (_publish != null || _stopped) return false;
    final length = lines
        .where((line) => !isBlankLine(line.text))
        .fold<int>(0, (sum, line) => sum + line.normalized.length + 1);
    if (length == 0) return false;
    final id = 'range-$start-$end';
    _retainPartialRange();
    index = OnlineTxtIndex(
      false,
      confirmed: false,
      chapters: [
        Chapter(
          id: id,
          ordinal: 0,
          title: '',
          contentPath: 'content/1/$id.json',
          textLength: length,
        ),
      ],
      source: SourceContentIndex(
        format: 'txt',
        sourceDigest: '',
        sourceBytes: end,
        charset: encoding.charset,
        chapters: {
          id: [start, end],
        },
      ),
    );
    return true;
  }

  Future<Locator?> resolve(Locator locator) async {
    final legacy = RegExp(r'^txt-(\d+)$').firstMatch(locator.chapterId);
    if (legacy == null) {
      if (index!.chapters.any((c) => c.id == locator.chapterId)) return locator;
      final provisional = prefixId.firstMatch(locator.chapterId);
      if (provisional == null) return null;
      final start = int.parse(provisional[1]!),
          end = int.parse(provisional[2]!);
      if (start >= end || end > file.length) return null;
      final lines = await _lines(start, end);
      final n = TxtChapterSource.paragraphOf(locator.blockId) ?? 0;
      final line = lines.where((l) => !isBlankLine(l.text)).elementAtOrNull(n);
      return line == null ? null : locateByte(locator, line.start);
    }
    final segment = int.parse(legacy[1]!);
    if (segment >= _oldCount) return null;
    final offset = await _cut(segment);
    final end = await _cut(segment + 1);
    final row = int.tryParse(locator.blockId.replaceFirst('b', '')) ?? 0;
    final lines = await _lines(offset, end);
    if (row >= lines.length || row < 0) return null;
    return locateByte(locator, lines[row].start);
  }

  Future<List<NativeTxtLine>> _lines(int from, int end) async {
    final bytes = await file.read(from, end - from);
    final stream = NativeTxtStream(charset: encoding.charset, offset: from);
    try {
      return stream.feed(bytes, finish: true);
    } finally {
      stream.close();
    }
  }

  Future<Locator?> locateByte(Locator point, int at) async {
    final info = index!;
    final table = info.source!;
    final chapter = info.chapters
        .where((c) => (table.chapters[c.id]!.last as int) > at)
        .firstOrNull;
    if (chapter == null) return null;
    final range = table.chapters[chapter.id]!;
    final starts = table.txtSectionStarts[chapter.id];
    final near = starts?.where((s) => s.byteOffset <= at).lastOrNull;
    final start = near?.byteOffset ?? range[0] as int;
    if (at <= start) {
      return point.copyWith(
        chapterId: chapter.id,
        blockId: 'b${(near?.paragraph ?? 0) + 1}',
        utf16Offset: at < start ? 0 : point.utf16Offset,
      );
    }
    final lines = await _lines(
      start,
      range.last as int > at + 131072 ? at + 131072 : range.last as int,
    );
    var i = near?.paragraph ?? 0;
    for (final line in lines) {
      if (isBlankLine(line.text)) continue;
      i++;
      if (line.end > at || line.start >= at) {
        final position = point.utf16Offset.clamp(0, line.normalized.length);
        return point.copyWith(
          chapterId: chapter.id,
          blockId: 'b$i',
          utf16Offset: position,
        );
      }
    }
    return null;
  }

  String resolveResource(String key) => kindle?.resolve(key) ?? '';
  Future<void> close() async {
    stopIndex();
    try {
      await _scanning;
    } catch (_) {
      /* 已在请求处报告或取消。 */
    }
    kindle?.close();
  }
}
