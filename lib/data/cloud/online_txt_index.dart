import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart';

import '../../domain/models/book.dart';
import '../../domain/models/book_document.dart';
import '../../domain/models/source_content_index.dart';
import '../../domain/services/book_parser.dart';
import '../../domain/services/publication_file.dart';
import '../../engine/parsers/txt/txt_parser.dart';
import '../../engine/parsers/txt/txt_source_lines.dart';

/// 快照是本地 TXT 解析器的输出，目录和正文始终使用相同章节及字节位置。
class OnlineTxtIndex {
  OnlineTxtIndex(
    this.complete, {
    this.chapters = const [],
    List<TocNode>? toc,
    this.source,
    this.confirmed = true,
  }) : toc = toc ?? [];
  final bool complete, confirmed;
  final List<Chapter> chapters;
  final List<TocNode> toc;
  final SourceContentIndex? source;

  // 尚未判定建章规则时，临时坐标按原件的字节范围区分，避免与将来的 ch0001 同名。
  // 正文成立后按段落来源重定位。中途退出再进入也能识别，临时范围不进入正式目录。
  static OnlineTxtIndex prefix(List<Chapter> input, SourceContentIndex index) {
    final chapters = <Chapter>[];
    final ranges = <String, List<Object>>{};
    for (final c in input) {
      final range = index.chapters[c.id]!;
      final id = 'range-${range.first}-${range.last}';
      ranges[id] = range;
      chapters.add(
        Chapter(
          id: id,
          ordinal: c.ordinal,
          title: '',
          contentPath: 'content/1/$id.json',
          textLength: c.textLength,
        ),
      );
    }
    return OnlineTxtIndex(
      false,
      confirmed: false,
      chapters: chapters,
      source: SourceContentIndex(
        format: 'txt',
        sourceDigest: '',
        sourceBytes: index.sourceBytes,
        charset: index.charset,
        chapters: ranges,
      ),
    );
  }

  Uint8List encode() => utf8.encode(
    jsonEncode([
      source!.toJson(),
      [
        for (final c in chapters) [c.id, c.title, c.textLength],
      ],
      [for (final node in toc) node.toJson()],
    ]),
  );
  static OnlineTxtIndex decode(Uint8List data, int length, String charset) {
    final raw = jsonDecode(utf8.decode(data)) as List;
    final source = SourceContentIndex.fromJson(raw[0]);
    if (source.format != 'txt' ||
        source.sourceBytes != length ||
        source.charset != charset) {
      throw const FormatException();
    }
    final chapters = <Chapter>[];
    var end = 0;
    for (final row in raw[1]) {
      final String id = row[0];
      final range = source.chapters[id]!;
      if ((range.first as int) < end ||
          (range.last as int) > length ||
          (range.last as int) <= (range.first as int)) {
        throw const FormatException();
      }
      end = range.last as int;
      chapters.add(
        Chapter(
          id: id,
          ordinal: chapters.length,
          title: row[1],
          contentPath: 'content/1/$id.json',
          textLength: row[2],
        ),
      );
    }
    if (chapters.isEmpty) throw const FormatException();
    return OnlineTxtIndex(
      true,
      chapters: chapters,
      source: source,
      toc: [for (final node in raw[2]) TocNode.fromJson(node)],
    );
  }
}

// 没有换行的超长首段，扫描器会一直保留到 EOF。先交付可完整解码的前缀，
// 原始字节仍由同一个本地扫描器继续消费，不在正文中插入分段符。
OnlineTxtIndex? _firstParagraph(Uint8List bytes, String charset) {
  for (var end = bytes.length; end > bytes.length - 4; end--) {
    if (charset.startsWith('UTF-16') && end.isOdd) continue;
    final scan = NativeTxtStream(charset: charset);
    try {
      final lines = scan.feed(
        Uint8List.sublistView(bytes, 0, end),
        finish: true,
      );
      if (lines.length != 1) return null;
      final line = lines.single;
      if (line.normalized.endsWith('\uFFFD')) continue;
      if (line.normalized.trim().isEmpty) return null;
      final id = 'range-${line.start}-$end';
      return OnlineTxtIndex(
        false,
        confirmed: false,
        chapters: [
          Chapter(
            id: id,
            ordinal: 0,
            title: '',
            contentPath: 'content/1/$id.json',
            textLength: line.normalized.length + 1,
          ),
        ],
        source: SourceContentIndex(
          format: 'txt',
          sourceDigest: '',
          sourceBytes: end,
          charset: charset,
          chapters: {
            id: [line.start, end],
          },
        ),
      );
    } on FormatException {
      // 样本可能止于多字节字符中间。
    } finally {
      scan.close();
    }
  }
  return null;
}

typedef _Start = ({
  SendPort port,
  int length,
  String folder,
  String charset,
  String? pattern,
  bool sections,
  Uint8List? cache,
});
typedef _Result = ({OnlineTxtIndex index, Uint8List? encoded});

/// 一批一应答。首批足够排版后暂停，真正上屏再继续。后续请求可以被手动操作抢先。
class OnlineTxtWorker {
  final _messages = ReceivePort();
  final _cancel = ReadCancellation();
  final _resume = Completer<void>();
  final _first = Completer<void>();
  Future<void> get first => _first.future;
  Isolate? _isolate;
  void resume() {
    if (!_resume.isCompleted) _resume.complete();
  }

  void close() {
    _cancel.cancel();
    if (!_first.isCompleted) _first.completeError(const ReadCancelled());
    resume();
    _messages.close();
    _isolate?.kill(priority: Isolate.immediate);
  }

  Future<void> run({
    required PublicationFile file,
    required String folder,
    required String charset,
    required String? pattern,
    required bool sections,
    required Uint8List? cached,
    void Function(double)? onProgress,
    required void Function(OnlineTxtIndex index, Uint8List? encoded) publish,
  }) async {
    try {
      final out = _messages.sendPort;
      _isolate = await Isolate.spawn(
        _scan,
        (
          port: out,
          length: file.length,
          folder: folder,
          charset: charset,
          pattern: pattern,
          sections: sections,
          cache: cached,
        ),
        onError: out,
        onExit: out,
        debugName: 'txt-index',
      );
      if (_cancel.cancelled) throw const ReadCancelled();
      var offset = 0;
      await for (final message in _messages) {
        if (_cancel.cancelled) throw const ReadCancelled();
        if (message is _Result) {
          publish(message.index, message.encoded);
          if (!_first.isCompleted) _first.complete();
          if (message.index.complete) return;
        } else if (message is SendPort) {
          // 工作线程申请下一批时，上一批已交给原建章器。中段恢复不算从头扫过。
          if (offset != 0) onProgress?.call(offset / file.length);
          if (_first.isCompleted) await _resume.future;
          final size = math.min(
            file.length - offset,
            offset == 0 ? math.min(file.chunk, 65536) : 262144,
          );
          final bytes = await file.readAt(
            offset,
            size,
            priority: _first.isCompleted
                ? ReadPriority.indexing
                : ReadPriority.visible,
            cancel: _cancel,
          );
          offset += size;
          message.send(bytes);
        } else {
          throw FormatException(
            message is List ? message.first.toString() : '正文扫描已中断',
          );
        }
      }
      throw const ReadCancelled();
    } catch (error, stack) {
      if (!_first.isCompleted) _first.completeError(error, stack);
      rethrow;
    } finally {
      close();
    }
  }
}

Future<void> _scan(_Start args) async {
  final out = args.port;
  if (args.cache case final data?) {
    try {
      final saved = OnlineTxtIndex.decode(data, args.length, args.charset);
      out.send((index: saved, encoded: null));
      return;
    } catch (_) {
      /* 派生索引校验未通过时直接用原文件重建。 */
    }
  }
  final requests = ReceivePort();
  var emitted = false, confirmed = false;
  Stream<Uint8List> bytes() async* {
    final it = StreamIterator(requests);
    var read = 0;
    while (read < args.length) {
      out.send(requests.sendPort);
      if (!await it.moveNext()) throw const ReadCancelled();
      final b = it.current as Uint8List;
      read += b.length;
      yield b;
      if (!emitted && read == b.length && read < args.length) {
        final partial = _firstParagraph(b, args.charset);
        if (partial != null) {
          out.send((index: partial, encoded: null));
          emitted = true;
        }
      }
    }
  }

  final watch = Stopwatch()..start();
  final parser = TxtParser(
    sourceLinesFactory: (_, charset, _) =>
        TxtSourceLines('', charset, input: bytes()),
  );
  try {
    final doc = await parser.parse(
      ParseRequest(
        format: BookFormat.txt,
        sourcePath: '',
        textPath: '',
        txt: TxtOptions(
          charset: args.charset,
          chapterPattern: args.pattern,
          forceSectionFallback: args.sections,
        ),
        displayName: 'book.txt',
        workDir: args.folder,
        contentVersion: 1,
        indexedContent: true,
      ),
      sourceLength: args.length,
      onProgress: (_) {},
      isCancelled: () => false,
      onIndex: (chapters, toc, index, known) {
        if (emitted && known == confirmed && watch.elapsedMilliseconds < 600) {
          return;
        }
        final snapshot = known
            ? OnlineTxtIndex(false, chapters: chapters, toc: toc, source: index)
            : OnlineTxtIndex.prefix(chapters, index);
        out.send((index: snapshot, encoded: null));
        emitted = true;
        confirmed = known;
        watch.reset();
      },
    );
    final finalIndex = OnlineTxtIndex(
      true,
      chapters: doc.chapters,
      toc: doc.toc,
      source: doc.sourceIndex,
    );
    out.send((index: finalIndex, encoded: finalIndex.encode()));
  } finally {
    requests.close();
  }
}
