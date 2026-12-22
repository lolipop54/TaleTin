import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart';

import '../../../core/errors/import_error.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/services/toc_entry_index.dart';
import '../../normalization/text_decoding.dart';
import 'epub_archive.dart';
import 'publication_section_slices.dart';
import 'publication_section_store.dart';
import 'publication_spread_chapters.dart';
import 'publication_style_tree.dart';
import '../../styles/chapter_styler.dart';
import 'xhtml_blocks.dart';

bool _needsSections(int textLength, int htmlBytes) =>
    textLength >= publicationSectionMinText ||
    htmlBytes >= publicationSectionMinHtml;

/// 只在一本 Kindle 新书导入期间使用。保存已校验并改写好链接的长章，
/// 避免写分段时再次从原书解出记录、拼接 HTML 和改写链接。
final class KindleSectionSources {
  final _sources = <String, Uint8List>{};
  int _remaining = 12 * 1024 * 1024;

  void retain(String path, Uint8List bytes, int textLength, int htmlBytes) {
    if (!_needsSections(textLength, htmlBytes) ||
        bytes.length > 512 * 1024 ||
        bytes.length > _remaining ||
        _sources.containsKey(path)) {
      return;
    }
    // 子视图可能引用整批缓冲区。预算只允许留下当前条目的字节。
    _sources[path] = bytes.length == bytes.buffer.lengthInBytes
        ? bytes
        : Uint8List.fromList(bytes);
    _remaining -= bytes.length;
  }

  Uint8List? take(String path) => _sources.remove(path);
}

/// 在导入的暂存目录生成选择性缓存。原 ZIP 和导入时确定的章、块编号保持原样。
Future<void> preparePublicationReadingSections(
  EpubArchive archive,
  String directory,
  String digest,
  List<Chapter> chapters,
  Map<String, List<Object>> sources,
  List<String>? cover,
  List<TocNode> toc,
  Map<String, Map<String, double?>> positions,
  Set<String> availableImages,
  String? Function(String) css,
  ImageResolver images,
  bool Function() cancelled, {
  KindleSectionSources? sectionSources,
}) async {
  final titles = collectTocTitles(toc);
  final styleBook =
      cover != null &&
      publicationCssMode != 'legacy' &&
      PublicationStyleTree.bind(directory, digest);
  // 同时只保留当前章和上一章。超大单章沿用顺序处理，避免翻倍占用内存。
  const parallelLimit = 1024 * 1024;
  Future<void>? previous;
  try {
    for (final chapter in chapters) {
      if (cancelled()) throw const ImportFailure(ImportErrorCode.cancelled);
      final path = sources[chapter.id]!.single as String;
      final size = archive.find(path)!.size;
      if (!_needsSections(chapter.textLength, size)) {
        continue;
      }
      if (previous != null && size > parallelLimit) {
        await previous;
        previous = null;
      }
      archive.resetTotalBudget();
      final raw = sectionSources?.take(path) ?? archive.readBytes(path);
      final parsed = XhtmlBlockBuilder(
        allowRemoteImages: cover != null,
        legacyMobi: archive.legacyMobi,
        basePath: path,
        buildTextMap: false,
        containsResource: archive.contains,
        styleTextResolver: css,
        styleBook: styleBook ? digest : null,
        resolveImage: images,
      ).convertBytes(raw);
      if (parsed.textLength != chapter.textLength) continue;
      final body = withPublicationSpreadChapters(
        ChapterContent(
          chapterId: chapter.id,
          blocks: parsed.blocks,
          tables: parsed.tables,
          epubDetailsRevision: kEpubDetailsRevision,
          stylesJson: parsed.stylesJson,
          displaySourceJson: cover == null
              ? parsed.displaySourceJson
              : parsed.displayWithCover(
                  cover,
                  path,
                  first: chapter.ordinal == 0,
                  title: chapter.title,
                ),
        ),
        titles[chapter.id] ?? const [],
        positions: positions[path],
        continuation: cover == null && isKindleContinuation(path),
      );
      final cuts = publicationSectionBoundaries(body);
      // 前一章只在内存中查找链接位置，当前章的读取、样式和所有写入由导入任务负责。
      await previous;
      previous = null;
      final content = ChapterStyler.toStylesOnly(ChapterStyler.apply(body));
      final chunk = PublicationSectionStore(directory, chapter.id, digest);
      // 单独的后台任务只接收本章数据，不能接收归档句柄或写暂存区。
      final parallel =
          cuts.isNotEmpty &&
          raw.length <= parallelLimit &&
          !ProcessingFeatures.experiments;
      final task = _saveSection(
        chunk,
        chapter,
        path,
        raw,
        content,
        cuts,
        availableImages,
        archive.legacyMobi,
        parallel,
      );
      if (parallel) {
        previous = task;
      } else {
        await task;
      }
    }
  } finally {
    await previous;
  }
}

Future<void> _saveSection(
  PublicationSectionStore store,
  Chapter chapter,
  String path,
  Uint8List raw,
  ChapterContent content,
  List<int> cuts,
  Set<String> images,
  bool legacyMobi,
  bool parallel,
) async {
  Map<String, (String, int)> anchors() => publicationImportAnchors(
    decodeTextBytes(raw),
    chapter,
    path,
    images: images,
    legacyMobi: legacyMobi,
  );
  final locations = cuts.isEmpty
      ? const <String, (String, int)>{}
      : parallel
      ? await Isolate.run(anchors)
      : anchors();
  try {
    store.write(content, cuts, locations, importing: true);
  } on FileSystemException {
    // 这份数据可在读章时重建。写入失败时仍可用原 ZIP 阅读。
  }
}

final _possibleAnchor = RegExp(r'id|<a\b', caseSensitive: false);

Map<String, (String, int)> publicationImportAnchors(
  String html,
  Chapter chapter,
  String archivePath, {
  required Set<String> images,
  required bool legacyMobi,
}) {
  // 只有 id 或 a[name] 能成为跳转目标，无此类标签时不再重建一次正文。
  if (!_possibleAnchor.hasMatch(html)) return const {};
  final fast = XhtmlBlockBuilder.sectionAnchors(
    html,
    archivePath,
    images,
    legacyMobi,
  );
  // 原生转换无法逐字还原内容时，仍以读取旧书所用的完整映射为准。
  return fast ??
      publicationSectionAnchors(
        html,
        chapter,
        archivePath,
        images: images,
        legacyMobi: legacyMobi,
      );
}
