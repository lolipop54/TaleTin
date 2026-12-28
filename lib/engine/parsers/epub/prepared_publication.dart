import 'dart:isolate';
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart' show NativeSha256;

import 'package:html/dom.dart';

import '../../../domain/models/book_document.dart';
import '../../../domain/services/content_session.dart';
import '../../../domain/services/toc_entry_index.dart';
import '../../layout/vertical/writing_direction.dart';
import '../../normalization/locator_mapper.dart';
import '../../styles/chapter_styler.dart';
import 'epub_archive.dart' show resolveEntryPath;
import 'html_anchor_index.dart';
import 'publication_section_slices.dart';
import 'publication_section_store.dart';
import 'publication_spread_chapters.dart';
import 'xhtml_blocks.dart';

typedef PublicationDraft = ({PublicationSectionPlan plan, List<int> cuts});

/// 离线读取、导入分节和已备齐资源的网络章节共用。回调只读当前线程可用的
/// 数据，网络层必须先取好所需条目。原生转换一次即可同时得到正文和锚点。
({ChapterContent content, XhtmlBlocks parsed, Document? document})
readPublicationChapter({
  required String path,
  required String chapterId,
  required Object source,
  required ImageResolver resolveImage,
  required String? Function(String) styleTextResolver,
  required bool allowRemoteImages,
  required bool legacyMobi,
  bool buildTextMap = false,
  bool Function(String)? containsResource,
  Set<String>? remoteCatalog,
  String? styleBook,
  void Function(String)? onFirstMath,
  List<String>? coverEntries,
  int ordinal = 0,
  String? title,
  bool? openingVertical,
}) {
  final builder = XhtmlBlockBuilder(
    basePath: path,
    buildTextMap: buildTextMap,
    allowRemoteImages: allowRemoteImages,
    remoteCatalog: remoteCatalog,
    containsResource: containsResource,
    legacyMobi: legacyMobi,
    resolveImage: resolveImage,
    styleTextResolver: styleTextResolver,
    styleBook: styleBook,
    onFirstMath: onFirstMath,
  );
  final parsed = source is Uint8List
      ? builder.convertBytes(source)
      : builder.convert(source as String);
  return (
    document: builder.document,
    parsed: parsed,
    content: ChapterContent(
      chapterId: chapterId,
      blocks: parsed.blocks,
      tables: parsed.tables,
      epubDetailsRevision: kEpubDetailsRevision,
      stylesJson: parsed.stylesJson,
      displaySourceJson: coverEntries == null
          ? parsed.displaySourceJson
          : parsed.displayWithCover(
              coverEntries,
              path,
              first: ordinal == 0,
              title: title,
              openingVertical: openingVertical,
            ),
    ),
  );
}

/// 容器适配器完成条目准备后，共用同一 HTML、样式和整页图转换。
/// 只将解压好的必要资源交给工作线程，转换时不进行文件或网络 I/O。
Future<
  ({
    ChapterContent content,
    String? title,
    Map<String, BodyAnchor> anchors,
    Set<String> remotePictures,
    PublicationDraft? draft,
  })
>
preparedPublicationChapter({
  required String path,
  required String chapterId,
  required String source,
  required Map<String, ResolvedImage> images,
  required Map<String, String> css,
  required bool fixedLayout,
  bool continuation = false,
  bool legacyMobi = false,
  Set<String> markers = const {},
  Set<String> fragments = const {},
  List<String>? coverEntries,
  int ordinal = 0,
  String? title,
  List<TocTitleRef> titles = const [],
  String? sectionIdentity,
  int htmlBytes = 0,
}) => Isolate.run(() {
  final remotePictures = <String>{};
  final result = readPublicationChapter(
    path: path,
    chapterId: chapterId,
    source: source,
    allowRemoteImages: coverEntries != null,
    remoteCatalog: remotePictures,
    buildTextMap: markers.isNotEmpty || fragments.isNotEmpty,
    legacyMobi: legacyMobi,
    resolveImage: (name) => images[name],
    styleTextResolver: (name) => css[name],
    coverEntries: coverEntries,
    ordinal: ordinal,
    title: title,
  );
  final body = result.content;
  final anchors = result.document == null
      ? const <String, BodyAnchor>{}
      : publicationBodyPositions(
          body,
          result.document!,
          result.parsed,
          markers,
          fragments,
          path,
          (entry) => images[entry]?.resourcePath,
        );
  final content = withPublicationSpreadChapters(
    ChapterStyler.toStylesOnly(ChapterStyler.apply(body)),
    titles,
    positions: {for (final e in anchors.entries) e.key: e.value.fraction},
    fixedLayout: fixedLayout,
    continuation: continuation,
  );
  // 同一次转换顺手算切点，避免把整章复制回工作线程或让界面遍历整棵样式树。
  PublicationDraft? draft;
  if (sectionIdentity != null &&
      needsPublicationSections(content.textLength, htmlBytes) &&
      !hasVerticalBody(content)) {
    final cuts = publicationSectionBoundaries(content);
    if (cuts.isNotEmpty) {
      draft = (
        plan: PublicationSectionPlan.draft(content, cuts, sectionIdentity),
        cuts: cuts,
      );
    }
  }
  return (
    remotePictures: remotePictures,
    content: content,
    title: result.parsed.headingTitle,
    anchors: anchors,
    draft: draft,
  );
});

/// 标记用 HTML 注释，不增加元素，不改变 CSS 的相邻、首子元素选择器或正文链接。
/// 复用转换器刚生成的 DOM 与文本映射，只把落点传回主线程。空锚点与离线
/// ChapterAnchorMap 一样取后面第一段文字。纯图片结尾没有文字时保留图片位置。
Map<String, BodyAnchor> publicationBodyPositions(
  ChapterContent body,
  Document document,
  XhtmlBlocks result,
  Set<String> markers,
  Set<String> fragments,
  String path,
  String? Function(String) imagePath,
) {
  // EPUB 保留原元素，按阅读器既有的 id、旧式 name 与 URL 转义规则查找。
  // 多个目录项可指向同一元素。只为当前请求的片段保存位置。
  final targets = <Element, List<String>>{};
  if (fragments.isNotEmpty) {
    final index = HtmlAnchorIndex(document.querySelectorAll('[id],a[name]'));
    for (final key in fragments) {
      final target = index.find(key);
      if (target != null) (targets[target] ??= []).add(key);
    }
  }
  final byId = <String, (ContentBlock, int)>{};
  final images = <String, List<ContentBlock>>{};
  var total = 0;
  for (final block in body.blocks) {
    byId[block.id] = (block, total);
    if (block.kind == BlockKind.image && block.resourcePath != null) {
      (images[block.resourcePath!] ??= []).add(block);
    }
    total += block.textLength;
  }
  final locations = <String, BodyAnchor>{};
  final waiting = <String>{};
  final imageFallback = <String, ContentBlock>{};
  void put(String key, ContentBlock block, int offset) {
    final safe = snapToGrapheme(blockTextOf(block), offset);
    locations[key] = (
      chapterId: body.chapterId,
      blockId: block.id,
      offset: safe,
      fraction: total == 0
          ? 0.0
          : ((byId[block.id]!.$2 + safe) / total).clamp(0.0, 1.0),
    );
  }

  final stack = <Node>[document];
  while (stack.isNotEmpty) {
    final node = stack.removeLast();
    if (node is Element && targets.isNotEmpty) {
      final keys = targets[node];
      if (keys != null) waiting.addAll(keys);
    }
    if (node is Comment &&
        markers.isNotEmpty &&
        node.data?.startsWith('gt-point:') == true) {
      final key = node.data!.substring('gt-point:'.length);
      if (markers.contains(key)) waiting.add(key);
    } else if (node is Text && waiting.isNotEmpty) {
      final segment = result.textMap?.segmentOf(node);
      final block = byId[segment?.blockId]?.$1;
      if (block != null && segment != null) {
        for (final key in waiting) {
          put(key, block, segment.blockOffset);
        }
        waiting.clear();
        if (locations.length == markers.length + fragments.length) break;
      }
    } else if (node is Element &&
        (node.localName == 'img' || node.localName == 'image')) {
      final raw =
          node.attributes['src'] ??
          node.attributes['href'] ??
          node.attributes['xlink:href'];
      final entry = raw == null ? null : resolveEntryPath(path, raw);
      final candidates = entry == null ? null : images[imagePath(entry)];
      if (candidates != null && candidates.isNotEmpty) {
        final image = candidates.removeAt(0);
        for (final key in waiting) {
          imageFallback.putIfAbsent(key, () => image);
        }
      }
    }
    stack.addAll(node.nodes.reversed);
  }
  for (final key in waiting) {
    if (imageFallback[key] case final image?) put(key, image, 0);
  }
  return locations;
}

Future<String> publicationFontDigest(Uint8List bytes) => Isolate.run(() {
  final hash = NativeSha256();
  try {
    hash.add(bytes);
    return hash.finish();
  } finally {
    hash.close();
  }
});
