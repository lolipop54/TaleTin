/// TXT 解析适配器：按原编码读取正文，切成章节与段落块。
///
/// 输出与 EPUB 完全相同的 [BookDocument]（设计文档 6.1/6.3）：
/// 章节按标题行切分，标题行本身不再重复进正文（章节标题由阅读器顶部显示）；
/// 找不到可靠标题行时按受控大小生成「第 N 节」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/errors/import_error.dart';
import '../../../core/diagnostics/import_timing.dart';
import '../../../core/io/source_fingerprint.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/locator.dart';
import '../../../domain/models/source_content_index.dart';
import '../../../domain/models/source_position_preparation.dart';
import '../../../domain/services/book_parser.dart';
import '../../../domain/services/txt_chapter_sections.dart';
import '../../normalization/source_position_matcher.dart';
import '../../normalization/text_normalizer.dart';
import '../../styles/chapter_styler.dart';
import 'txt_chapter_rule.dart';
import 'txt_heading_scan.dart';
import 'txt_position_transfer.dart';
import 'txt_source_lines.dart';

/// 在字节流的批次边界发布已解析的范围。回调使用者不得改动构建器的集合。
typedef TxtIndexUpdate = void Function(
  List<Chapter> chapters,
  List<TocNode> toc,
  SourceContentIndex index,
  bool confirmed,
);

class TxtParser {
  const TxtParser({this.sourceLinesFactory});

  /// 性能对照可注入字节扫描实现，章节规则、分节与编号继续使用同一份代码。
  final TxtSourceLines Function(String, String, String?)? sourceLinesFactory;

  /// 无可靠目录时每节的目标字符数（按段落边界切分，不会切断段落）。
  static const int fallbackSectionChars = TxtChapterSections.targetLength;

  /// 分段数量护栏：极端输入不至于生成几万个章节文件。
  static const int maxChapters = 20000;

  /// 没有标题行时，正文开头部分归入的章节名
  static const String prefaceTitle = '卷首';

  Future<BookDocument> parse(
    ParseRequest request, {
    required ParseProgress onProgress,
    required bool Function() isCancelled,
    int? sourceLength,
    TxtIndexUpdate? onIndex,
  }) async {
    final timing = traceImportPerf ? ImportTiming('txt_parser') : null;
    final textPath = request.textPath;
    if (textPath == null) {
      throw const ImportFailure(ImportErrorCode.decodeFailed, '缺少正文文本');
    }
    final rule = TxtChapterRule(customPattern: request.txt?.chapterPattern);
    if (request.txt?.chapterPattern != null &&
        !TxtChapterRule.compileCustom(request.txt!.chapterPattern!)) {
      throw const ImportFailure(ImportErrorCode.decodeFailed, '章节规则不可用');
    }

    final forceSections = request.txt?.forceSectionFallback ?? false;
    final hints = request.txtPositionHints;
    final transfer =
        request.indexedContent &&
            hints != null &&
            hints.charset == (request.txt?.charset ?? 'UTF-8')
        ? TxtPositionTransfer(hints)
        : null;

    var builder = _ChapterBuilder(
      workDir: request.workDir,
      contentVersion: request.contentVersion,
      indexedContent: request.indexedContent,
      anchors: request.locationAnchors,
      transfer: transfer,
    );
    var useHeadings = false;
    var usesIndentedTxtHeadings = false;
    var usesCombinedTxtHeadings = false;
    var headingCount = 0;
    var waitingForSpecialBody = false;
    (TxtSourceLine, TxtHeading)? pendingSpecial;
    var section = 1;
    var started = false;
    var pendingVolume = false;
    builder.startChapter(_sectionTitle(section));

    // 无标题 TXT 的“第 N 节”本身就是章节。迁移历史书库时不能重新编号。
    final fallbackLength = request.preserveLegacyChapterBoundaries
        ? 8000
        : fallbackSectionChars;

    void addSectionLine(TxtSourceLine sourceLine) {
      final line = sourceLine.text;
      builder.addParagraph(
        sourceLine.normalizedText ?? normalizeParagraph(line),
        sourceLine,
      );
      if (builder.currentTextLength >= fallbackLength &&
          builder.chapters.length < maxChapters) {
        builder.closeChapter();
        builder.startChapter(_sectionTitle(++section));
      }
    }

    void applyHeadingLine(TxtSourceLine sourceLine, TxtHeading? heading) {
      final line = sourceLine.text;
      if (heading?.revisesTitle ?? false) {
        builder.renameChapter(heading!.title);
        builder.addParagraph(
          sourceLine.normalizedText ?? normalizeParagraph(line),
          sourceLine,
        );
      } else if (heading != null) {
        builder.closeChapter();
        if (heading.volumeTitle case final volume?) {
          usesCombinedTxtHeadings = true;
          builder.useHeadingGroups(heading.partTitle, volume);
        } else {
          usesIndentedTxtHeadings |= TxtChapterRule.hasIndent(line);
        }
        if (heading.kind == TxtHeadingKind.volume) {
          builder.startVolume(heading.title);
          pendingVolume = true;
        } else {
          builder.startChapter(heading.title);
          pendingVolume = false;
          started = true;
        }
      } else {
        if (!builder.hasOpenChapter && (!started || pendingVolume)) {
          builder.startChapter(prefaceTitle);
          started = true;
          pendingVolume = false;
        }
        builder.addParagraph(
          sourceLine.normalizedText ?? normalizeParagraph(line),
          sourceLine,
        );
      }
    }

    void addHeadingLine(TxtSourceLine sourceLine, TxtHeading? heading) {
      if (pendingSpecial case (final line, final title)) {
        pendingSpecial = null;
        applyHeadingLine(line, heading == null ? title : null);
      }
      if (heading != null && heading.requiresBody) {
        pendingSpecial = (sourceLine, heading);
      } else {
        applyHeadingLine(sourceLine, heading);
      }
    }

    // 原文件只顺序读取一次。未确定目录时先生成分节候选；第二个章题一到，
    // 只回放此前的短前段并切为按章生成。没有目录的书直接使用分节候选，
    // 不再重读整本。前段超过 64 Ki 字符后落临时文件，不把全书留在内存中。
    final prefix = _TxtPrefix(p.join(request.workDir, '.txt-prefix.tmp'));
    final totalBytes =
        sourceLength ??
        await File(request.indexedContent ? request.sourcePath : textPath)
            .length();
    var readBytes = 0;
    var lineCount = 0;
    final headingScan = TxtHeadingScan(rule);
    var locationMatches = <String, Locator?>{};
    final sourceLines = request.indexedContent
        ? sourceLinesFactory?.call(
                request.sourcePath,
                request.txt?.charset ?? 'UTF-8',
                textPath,
              ) ??
              TxtSourceLines(
                request.sourcePath,
                request.txt?.charset ?? 'UTF-8',
                preparedPath: textPath,
              )
        : TxtSourceLines(textPath, 'UTF-8');
    timing?.mark('setup');
    try {
      _checkCancelled(isCancelled);
      await for (final batch in sourceLines.readBatches(
        onBytes: (n) => readBytes += n,
      )) {
        for (final line in batch) {
          final blank = isBlankLine(line.text);
          if (!blank) transfer?.observe(line);
          final heading = forceSections
              ? null
              : headingScan.read(line.text, lineCount, blank: blank);
          if (forceSections) {
            if (!blank) addSectionLine(line);
          } else if (useHeadings) {
            if (!blank) addHeadingLine(line, heading);
          } else {
            prefix.add(line);
            if (!blank) {
              addSectionLine(line);
              if (heading == null && waitingForSpecialBody) headingCount++;
              waitingForSpecialBody = heading?.requiresBody ?? false;
              if (heading?.kind == TxtHeadingKind.chapter &&
                  !heading!.revisesTitle &&
                  !waitingForSpecialBody) {
                headingCount++;
              }
            }
            if (headingCount == 2) {
              useHeadings = true;
              builder.discard();
              builder = _ChapterBuilder(
                workDir: request.workDir,
                contentVersion: request.contentVersion,
                indexedContent: request.indexedContent,
                anchors: request.locationAnchors,
                transfer: transfer,
              );
              var replayed = 0;
              final replayScan = TxtHeadingScan(rule);
              await for (final previous in prefix.lines()) {
                final blank = isBlankLine(previous.text);
                final heading = replayScan.read(
                  previous.text,
                  replayed,
                  blank: blank,
                );
                if (!blank) addHeadingLine(previous, heading);
                if (++replayed % 2048 == 0) _checkCancelled(isCancelled);
              }
              prefix.dispose();
            }
          }
          if (++lineCount % 2048 == 0) {
            onProgress(totalBytes == 0 ? null : 0.95 * readBytes / totalBytes);
            _checkCancelled(isCancelled);
          }
        }
        if (onIndex != null &&
            readBytes < totalBytes &&
            (builder.chapters.isNotEmpty || builder.hasOpenChapter)) {
          builder.publish(
            onIndex,
            readBytes,
            request.txt?.charset ?? 'UTF-8',
            useHeadings || forceSections,
          );
        }
      }
      _checkCancelled(isCancelled);
      if (pendingSpecial case (final line, _)) applyHeadingLine(line, null);
      builder.closeChapter();
      locationMatches = builder.matches.finish();
      // 只有整份原文件摘要一致时，旧索引里的字节位置才可信。
      if (transfer != null && hints!.digest == sourceLines.digest) {
        locationMatches.addAll(builder.transferredPositions);
      }
    } finally {
      prefix.dispose();
    }
    timing?.mark('scan_decode_hash_headings');

    if (builder.chapters.isEmpty) {
      throw const ImportFailure(ImportErrorCode.emptyContent);
    }

    final meta = _splitName(request.displayName);
    timing?.report(
      counts: {
        'sourceBytes': totalBytes,
        'lines': lineCount,
        'chapters': builder.chapters.length,
      },
    );
    onProgress(1);
    return BookDocument(
      title: meta.title,
      author: meta.author,
      contentVersion: request.contentVersion,
      chapters: builder.chapters,
      toc: builder.toc,
      encoding: request.txt?.charset ?? '',
      tocRevision: kTocRevision,
      usesIndentedTxtHeadings: usesIndentedTxtHeadings,
      usesCombinedTxtHeadings: usesCombinedTxtHeadings,
      locationMatches: locationMatches,
      sourceIndex: !request.indexedContent
          ? null
          : SourceContentIndex(
              format: 'txt',
              sourceDigest: sourceLines.digest,
              sourceBytes: sourceLines.byteCount,
              sourceStamp: sourceLength != null
                  ? null
                  : sourceFingerprint(await File(request.sourcePath).stat()),
              charset: request.txt?.charset ?? 'UTF-8',
              chapters: builder.ranges,
              txtSectionStarts: builder.sectionStarts,
            ),
      warnings: useHeadings ? const [] : const [txtSectionFallbackWarning],
    );
  }

  static void _checkCancelled(bool Function() isCancelled) {
    if (isCancelled()) throw const ImportFailure(ImportErrorCode.cancelled);
  }

  static String _sectionTitle(int index) => '第 $index 节';

  /// 从文件名推断书名与作者：`《书名》作者：某某.txt`。
  ///
  /// 书名就是**文件名本身**（去掉扩展名，书名号、括号、版本说明全部原样保留），
  /// 与 EPUB 同一个口径（设计文档 6.2：文件名是用户自己给的那份，更可控）。
  /// 不做清洗是有教训的：之前那套「去掉开头一个开括号 + 结尾一个闭括号」的规则
  /// 把 `《修真界败类》（校对版全本）` 削成了 `修真界败类》（校对版全本`，
  /// 书架上就出现一个落单的 `》`（用户实测）。
  ///
  /// 作者仍从名字里的 `作者：某某` 取（书架上单独一行显示），取不到就留空。
  static _NameMeta _splitName(String fileName) {
    final full = p.basenameWithoutExtension(fileName).trim();
    final marker = full.indexOf(RegExp(r'作者[:：]'));
    if (marker < 0) return _NameMeta(title: full, author: '');
    final author = full
        .substring(marker)
        .replaceFirst(RegExp(r'^作者[:：]\s*'), '')
        .trim();
    final title = full.substring(0, marker).trim();
    // 「作者：某某.txt」这种极端命名：书名留空没有意义，退回完整文件名
    return _NameMeta(title: title.isEmpty ? full : title, author: author);
  }
}

class _NameMeta {
  const _NameMeta({required this.title, required this.author});
  final String title;
  final String author;
}

/// 按章收集块、写章节文件、组装目录。
class _ChapterBuilder {
  _ChapterBuilder({
    required this.workDir,
    required this.contentVersion,
    required this.indexedContent,
    required List<Locator> anchors,
    required this.transfer,
  }) : matches = SourcePositionMatcher(anchors);

  final String workDir;
  final int contentVersion;
  final bool indexedContent;
  final SourcePositionMatcher matches;
  final TxtPositionTransfer? transfer;
  final transferredPositions = <String, Locator>{};
  final ranges = <String, List<Object>>{};
  final sectionStarts = <String, List<TxtSectionStart>>{};
  final _sectionStarts = <TxtSectionStart>[];
  int _nextSectionOffset = TxtChapterSections.targetLength;
  int _start = 0, _end = 0;

  final List<Chapter> chapters = [];
  final List<TocNode> toc = [];
  String? _partTitle;
  (String?, String)? _volumeKey;
  List<TocNode>? _volumeChildren;
  final List<ContentBlock> _blocks = [];
  int _blockSeq = 0;
  String? _openTitle;
  int _currentTextLength = 0;

  bool get hasOpenChapter => _openTitle != null && _blockSeq > 0;

  int get currentTextLength => _currentTextLength;

  void startVolume(String title) {
    final key = (_partTitle, TxtChapterRule.volumeIdentity(title));
    if (key == _volumeKey) return;
    final children = <TocNode>[];
    _volumeKey = key;
    _volumeChildren = children;
    final part = _partTitle;
    toc.add(
      TocNode(title: part == null ? title : '$part·$title', children: children),
    );
  }

  void useHeadingGroups(String? part, String volume) {
    _partTitle = part ?? _partTitle;
    // 目录按卷展开。把篇名保留在卷头，区分不同篇里的同编号卷。
    startVolume(volume);
  }

  void renameChapter(String title) => _openTitle = title;

  void startChapter(String title) {
    _openTitle = title;
    _blocks.clear();
    _blockSeq = 0;
    _currentTextLength = 0;
    _sectionStarts.clear();
    _nextSectionOffset = TxtChapterSections.targetLength;
  }

  void addParagraph(String text, TxtSourceLine sourceLine) {
    if (text.isEmpty) return;
    if (_blockSeq == 0) _start = sourceLine.start;
    if (indexedContent && _currentTextLength >= _nextSectionOffset) {
      _sectionStarts.add((
        byteOffset: sourceLine.start,
        paragraph: _blockSeq,
        textOffset: _currentTextLength,
      ));
      _nextSectionOffset = TxtChapterSections.nextStartAfter(
        _currentTextLength,
      );
    }
    _end = sourceLine.end;
    _blockSeq++;
    final positions = transfer;
    if (positions != null && positions.hasAnchorAt(sourceLine.start)) {
      positions.restore(
        sourceLine.start,
        text,
        'ch${(chapters.length + 1).toString().padLeft(4, '0')}',
        'b$_blockSeq',
        transferredPositions,
      );
    }
    // 来源索引只需要字节边界和精确字符数，正文对象留到实际读章时创建。
    // 段间的一个位置权重与 ContentBlock.textLength 保持一致。
    _currentTextLength += text.length + 1;
    if (!indexedContent || !matches.isEmpty) {
      _blocks.add(
        ContentBlock(
          id: 'b$_blockSeq',
          kind: BlockKind.paragraph,
          runs: [TextRun(text)],
        ),
      );
      if (indexedContent && _blocks.length >= 128) _feedMatches();
    }
  }

  // 当前章可能还会延长。预览不能关闭真实构建器，也不能重复消费标题。
  void publish(TxtIndexUpdate send, int bytes, String charset, bool confirmed) {
    final id = 'ch${(chapters.length + 1).toString().padLeft(4, '0')}';
    final pending = hasOpenChapter
        ? Chapter(
            id: id,
            ordinal: chapters.length,
            title: _openTitle!,
            contentPath: 'content/$contentVersion/$id.json',
            textLength: _currentTextLength,
          )
        : null;
    final source = SourceContentIndex(
      format: 'txt',
      charset: charset,
      sourceDigest: '',
      sourceBytes: bytes,
      chapters: {
        ...ranges,
        if (pending != null) id: [_start, _end],
      },
      txtSectionStarts: {
        ...sectionStarts,
        if (pending != null && _currentTextLength >= kLongTxtChapterLength)
          id: [
            (byteOffset: _start, paragraph: 0, textOffset: 0),
            ..._sectionStarts,
          ],
      },
    );
    send(
      [...chapters, ?pending],
      confirmed ? toc : const [],
      source,
      confirmed,
    );
  }

  /// 结束当前章：写正文文件并登记章节与目录条目。
  void closeChapter() {
    final title = _openTitle;
    if (title == null || _blockSeq == 0) {
      _openTitle = null;
      _blocks.clear();
      return;
    }
    final id = 'ch${(chapters.length + 1).toString().padLeft(4, '0')}';
    final contentPath = 'content/$contentVersion/$id.json';
    _feedMatches();
    if (indexedContent) {
      ranges[id] = [_start, _end];
      if (_currentTextLength >= kLongTxtChapterLength) {
        sectionStarts[id] = [
          (byteOffset: _start, paragraph: 0, textOffset: 0),
          ..._sectionStarts,
        ];
      }
    } else {
      final content = ChapterContent(
        chapterId: id,
        blocks: List.of(_blocks),
        stylesJson: ChapterStyler.emptyTableJson,
      );
      File(p.join(workDir, '$id.json'))
          .writeAsBytesSync(content.encode(), flush: false);
    }
    chapters.add(
      Chapter(
        id: id,
        ordinal: chapters.length,
        title: title,
        contentPath: contentPath,
        textLength: _currentTextLength,
      ),
    );
    _appendToc(title, id);
    _openTitle = null;
    _blocks.clear();
    _currentTextLength = 0;
  }

  /// 有卷分组时章节挂到最近的卷下，否则平铺。
  void _appendToc(String title, String chapterId) {
    final node = TocNode(title: title, chapterId: chapterId);
    // 解析结束前目录不发布，直接追加即可，无需逐章复制整卷已有条目。
    (_volumeChildren ?? toc).add(node);
  }

  void discard() {
    if (indexedContent) return;
    for (final chapter in chapters) {
      File(p.join(workDir, '${chapter.id}.json')).deleteSync();
    }
  }

  void _feedMatches() {
    if (matches.isEmpty || _blocks.isEmpty) return;
    final id = 'ch${(chapters.length + 1).toString().padLeft(4, '0')}';
    matches.add(id, _blocks);
    if (indexedContent) _blocks.clear();
  }
}

/// 未确定切章方式时保留原始行；内存和磁盘都只缓存第二个章题前的部分。
class _TxtPrefix {
  _TxtPrefix(this.path);
  final String path;
  final _buffer = <TxtSourceLine>[];
  int _characters = 0;
  RandomAccessFile? _output;
  bool _spilled = false;

  void add(TxtSourceLine line) {
    _buffer.add(line);
    _characters += line.text.length + 1;
    if (_characters >= 64 * 1024) {
      _output ??= File(path).openSync(mode: FileMode.writeOnly);
      _spilled = true;
      _flush();
    }
  }

  void _flush() {
    if (_buffer.isEmpty) return;
    _output!.writeStringSync(
      '${_buffer.map((line) => jsonEncode([line.text, line.start, line.end, line.normalizedText])).join('\n')}\n',
    );
    _buffer.clear();
    _characters = 0;
  }

  Stream<TxtSourceLine> lines() async* {
    if (!_spilled) {
      yield* Stream.fromIterable(_buffer);
    } else {
      _flush();
      _output!.closeSync();
      _output = null;
      yield* File(path)
          .openRead()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .map((line) {
            final values = jsonDecode(line) as List;
            return TxtSourceLine(
              values[0] as String,
              values[1] as int,
              values[2] as int,
              normalizedText: values[3] as String?,
            );
          });
    }
  }

  void dispose() {
    _output?.closeSync();
    _output = null;
    _buffer.clear();
    if (_spilled && File(path).existsSync()) File(path).deleteSync();
  }
}
