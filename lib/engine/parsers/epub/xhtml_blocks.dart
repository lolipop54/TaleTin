/// EPUB HTML5 解析、正文转换和精确统计由 Rust 生成，Dart 接回既有正文模型。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:direct_read_rust/direct_read_rust.dart';
import 'package:html/dom.dart';

import '../../../core/diagnostics/import_timing.dart';
import '../../../core/diagnostics/reader_work_trace.dart';
import '../../../core/io/remote_picture.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/content_table.dart';
import '../../../domain/services/toc_entry_index.dart';
import 'toc_anchor_metadata.dart';
import '../../normalization/locator_mapper.dart';
import 'dom_text_map.dart';
import 'epub_archive.dart';
import 'book_styles.dart';
import 'publication_style_tree.dart';
import 'style_references.dart';
import 'xhtml_models.dart';
export 'xhtml_models.dart';
export 'style_references.dart';
export 'book_styles.dart';

class XhtmlBlockBuilder {
  XhtmlBlockBuilder({
    required this.basePath,
    required this.resolveImage,
    this.allowRemoteImages = true,
    this.remoteCatalog,
    this.containsResource,
    this.legacyMobi = false,
    this.importTiming,
    this.styles,
    this.styleResolver,
    this.styleTextResolver,
    this.styleBook,
    this.cssFiles = const {},
    this.cssTraceElement,
    this.onFirstMath,
    bool buildTextMap = true,
    this.statisticsOnly = false,
  }) : buildTextMap = buildTextMap && !statisticsOnly;
  final bool legacyMobi;
  final String basePath;
  final ImageResolver resolveImage;
  final bool allowRemoteImages;
  final Set<String>? remoteCatalog;

  /// 核对样式表中的书内资源，只查归档目录，不解压图片。
  final bool Function(String entryPath)? containsResource;
  final ImportTiming? importTiming;

  /// 全书样式表（可选）；为空时只读本章引用的样式。
  final BookStyles? styles;

  /// 按章节里 `<link rel="stylesheet">` 的绝对路径取样式（可选）。
  final BookStyles? Function(String entryPath)? styleResolver;

  /// 统一 CSS 路径：按归档条目取原始 CSS 文本（可选）。
  ///
  /// 和 [styleResolver] 二选一：传入它时，Rust 负责语法、选择器、层叠和继承，
  /// Dart 不再解析 CSS；没有它则继续走旧白名单（旧缓存/测试）。
  final String? Function(String entryPath)? styleTextResolver;
  final String? styleBook;

  /// 书内全部 CSS 文本（键是归档条目路径），供 Rust 在规则原位置展开 `@import`。
  final Map<String, String> cssFiles;

  /// 开发诊断按 data-gt-id 或 id 选一个元素，平时不收集声明轨迹。
  final String? cssTraceElement;

  /// 跳转到公式密集章时，允许在正文样式转换期间准备第一个真实公式。
  final void Function(String xml)? onFirstMath;
  final bool buildTextMap, statisticsOnly;
  Document? _document;
  Document? get document => _document;
  static const warningStylesheet = '部分排版样式已忽略';
  static const warningTable = '表格已简化，仅保留文字与图片';
  XhtmlBlocks convert(String source) =>
      _convert(source, () => NativeHtml(source));

  /// 原书字节直接进入 Rust；资源路径和正文模型仍由原来的规则处理。
  ///
  /// 样式树从已解析的 DOM 查引用，省去 Dart 端的第二份正文字符串。
  XhtmlBlocks convertBytes(Uint8List source) => _convert(
    styleBook == null ? utf8.decode(source, allowMalformed: true) : null,
    () => NativeHtml.bytes(source, previewMath: onFirstMath != null),
  );

  /// 网络文件要异步预取，本地文件可以在转换回调中直接读取。两者从相同的
  /// HTML 解析器取引用，避免另外一套 DOM 规则漏掉图片、内联导入或媒体样式。
  static ({Set<String> images, Set<String> styles}) dependencies(
    String source,
    String path,
  ) {
    final native = NativeHtml(source);
    try {
      final refs = native.references;
      final images = <String>{}, styles = <String>{};
      for (final raw in (refs['images'] as List).whereType<String>()) {
        if (resolveEntryPath(path, raw) case final entry?) images.add(entry);
      }
      resolvePublicationCssSources(
        path,
        refs['css'] as List? ?? const [],
        styleTextResolver: (name) {
          styles.add(name);
          return null;
        },
      );
      return (images: images, styles: styles);
    } finally {
      native.close();
    }
  }

  /// 本章实际使用的样式（全书 + 本章引用的文件 + 内联 `<style>`）。
  ///
  /// 统计、导入和读章三条路径必须用同一份结果，否则颜色／字号切出的 run 边界
  /// 会让首尾空白裁剪结果不同，正文长度就对不上。
  static BookStyles resolveChapterStyles({
    required String basePath,
    String? source,
    BookStyles? bookStyles,
    BookStyles? Function(String entryPath)? styleResolver,
  }) {
    final sheets = <BookStyles>[];
    if (bookStyles != null && !bookStyles.isEmpty) sheets.add(bookStyles);
    if (source != null) {
      for (final href in linkedStyleSheets(source)) {
        final entry = resolveEntryPath(basePath, href);
        if (entry == null) continue;
        final sheet = styleResolver?.call(entry);
        if (sheet != null && !sheet.isEmpty) sheets.add(sheet);
      }
      for (final css in inlineStyleBlocks(source)) {
        final sheet = BookStyles.parse({'inline.css': css});
        if (!sheet.isEmpty) sheets.add(sheet);
      }
    }
    return sheets.isEmpty ? BookStyles.none : BookStyles.combine(sheets);
  }

  BookStyles _resolveStyles(String? source) => resolveChapterStyles(
    basePath: basePath,
    source: source,
    bookStyles: styles,
    styleResolver: styleResolver,
  );

  /// TOC-only source mapping. Keep the full DOM and source pieces native and
  /// transfer only target blocks; grapheme snapping remains the Locator rule.
  static Map<String, double?>? anchorPositions(
    String source,
    String basePath,
    Iterable<String> fragments,
  ) {
    final wanted = anchorCandidates(fragments);
    final native = NativeHtml(source);
    try {
      final metadata = _metadata(
        native.references,
        basePath,
        (entry) => ResolvedImage(resourcePath: entry, width: 0, height: 0),
      );
      final data = native.anchorPositions({
        ...metadata,
        'anchors': wanted.toList(),
      });
      return decodeAnchorPositions(data, fragments);
    } finally {
      native.close();
    }
  }

  // 使用与 ChapterAnchorMap 相同的图像占位和内联样式，只取位置相关块。
  static Map<String, (String, int)>? sectionAnchors(
    String source,
    String basePath,
    Set<String> images,
    bool legacyMobi,
  ) {
    final native = NativeHtml(source);
    try {
      final refs = native.references;
      final metadata = _metadata(
        refs,
        basePath,
        (path) => images.contains(path)
            ? ResolvedImage(resourcePath: path, width: 0, height: 0)
            : null,
        allowRemote: !legacyMobi,
      );
      final css = resolvePublicationCssSources(
        basePath,
        refs['css'] as List? ?? const [],
      );
      final result = native.anchorPositions({
        ...metadata,
        'documentPath': basePath,
        if (legacyMobi) 'legacyMobi': true,
        if (css.sources.isNotEmpty) 'cssSources': css.sources,
        if (css.sources.isNotEmpty) 'cssFiles': css.files,
        'unifiedCss': true,
        'displaySource': true,
        'sectionAnchors': true,
      });
      if (result['ok'] != true || result['keys'] == null) return null;
      final points = result['points'] as Map;
      final blocks = result['blocks'] as Map;
      final locations = <String, (String, int)>{};
      for (final key in (result['keys'] as List).cast<String>()) {
        if (!points.containsKey(key)) return null;
        if (points[key] case [String id, int offset]) {
          final text = (blocks[id] as List)[1] as String;
          locations[key] = (id, snapToGrapheme(text, offset));
        }
      }
      return locations;
    } finally {
      native.close();
    }
  }

  XhtmlBlocks _convert(String? source, NativeHtml Function() open) {
    // 只在性能包细分按需正文转换，避免把图片提取、原生转换和Dart模型
    // 都误称为HTML解析；这些阶段包含在上层content.worker内，不能重复相加。
    final trace = ReaderWorkTrace.start('content.xhtml.convert', {
      'textMap': buildTextMap,
      'statisticsOnly': statisticsOnly,
    });
    final NativeHtml native;
    try {
      native = importTiming?.detail('html_dom_parse', open) ?? open();
      trace?.mark('native_parse');
    } catch (error) {
      trace?.finish(status: error.runtimeType.toString());
      rethrow;
    }
    try {
      final references = native.references;
      if (references['firstMath'] case final String xml) onFirstMath?.call(xml);
      trace?.mark('native_references');
      if (trace != null) {
        trace.details['imageRefs'] = (references['images'] as List).length;
        trace.details['linkRefs'] = (references['links'] as List).length;
      }
      final metadata = _metadata(
        references,
        basePath,
        resolveImage,
        allowRemote: allowRemoteImages && !legacyMobi,
        catalog: remoteCatalog,
      );
      metadata['documentPath'] = basePath;
      if (legacyMobi) metadata['legacyMobi'] = true;
      if (trace != null) metadata['cssDiagnostics'] = true;
      if (cssTraceElement case final target?) {
        metadata['cssTraceElement'] = target;
      }
      // 统一 CSS：Dart 只按文档顺序读出原始字节，语法、匹配、层叠、继承都在 Rust。
      if (!statisticsOnly && styleBook != null) {
        metadata['cssBook'] = styleBook!;
        if (publicationCssMode == 'tree') metadata['cssFullScan'] = true;
      } else if (!statisticsOnly &&
          (styleTextResolver != null ||
              (styles == null && styleResolver == null))) {
        final resolved = resolvePublicationCssSources(
          basePath,
          references['css'] as List? ?? const [],
          styleTextResolver: styleTextResolver,
          cssFiles: cssFiles,
        );
        if (resolved.sources.isNotEmpty) {
          metadata['cssSources'] = resolved.sources;
          metadata['cssFiles'] = resolved.files;
        }
      } else {
        // 旧白名单路径：只给没有统一来源的旧缓存/测试使用。
        final bookStyles = statisticsOnly
            ? BookStyles.none
            : _resolveStyles(source);
        if (!bookStyles.isEmpty) metadata['styles'] = bookStyles.toJson();
      }
      if (!statisticsOnly) {
        metadata['displaySource'] = true;
        // 正式路径（没有旧 styles／styleResolver）一律走统一引擎；只有测试或
        // 极旧缓存仍显式传旧表时才保留旧匹配。这样生产里不会再落到 Rust
        // `styles.rs` 的 Props 路径。
        final legacy = styles != null || styleResolver != null;
        if (styleTextResolver != null || !legacy) {
          metadata['unifiedCss'] = true;
        }
      }
      trace?.mark('resolve_resources');
      Map<String, dynamic> convert() => native.convert(
        metadata,
        statisticsOnly: statisticsOnly,
        buildTextMap: buildTextMap,
      );
      final result =
          importTiming?.detail('blocks_and_text_map', convert) ?? convert();
      if (result['cssError'] case final String error) {
        throw FormatException(error);
      }
      if (trace != null && result['cssDiagnostics'] is Map) {
        trace.details['css'] = result['cssDiagnostics'];
      }
      final display = result['displaySource'];
      final contains = containsResource;
      if (contains != null &&
          display is Map &&
          display['backgroundResources'] is List) {
        display['backgroundResources'] = [
          for (final path
              in (display['backgroundResources'] as List).whereType<String>())
            if (path.startsWith('res/') && contains(path.substring(4))) path,
        ];
      }
      trace?.mark('native_convert_and_transfer');
      DomTextMap? textMap;
      if (buildTextMap) {
        final nodes = <int, Node>{};
        final document = Document();
        Node decode(List<dynamic> data) {
          final tag = data[1] as String;
          final Node node = data[0] == 0
              ? document
              : tag.isNotEmpty
              ? document.createElementNS(data[6] as String?, tag)
              : data[3] == true
              ? Comment(data[2] as String)
              : Text(data[2] as String);
          nodes[data[0] as int] = node;
          if (node is Element) {
            node.attributes.addAll((data[4] as Map).cast<String, String>());
          }
          for (final child in data[5] as List) {
            node.nodes.add(decode(child as List));
          }
          return node;
        }

        decode(result['dom'] as List);
        _document = document;
        final builder = DomTextMapBuilder();
        final blocks = (result['blocks'] as List)
            .map(
              (b) => ContentBlock.fromJson((b as Map).cast<String, Object?>()),
            )
            .toList();
        final byId = {for (final b in blocks) b.id: b};
        for (final entry in result['pieces'] as List) {
          final id = entry[0] as String;
          builder.addBlock(
            id,
            byId[id]!.runs.map((r) => r.text).join(),
            [
              for (final p in entry[1] as List)
                SourcePiece(
                  node: p[0] == null ? null : nodes[p[0]] as Text,
                  raw: p[1] as String,
                  runIndex: p[2] as int,
                  displayBreaks: (p[3] as List).cast<int>(),
                ),
            ],
            keepTrailingRuns: entry.length > 2
                ? (entry[2] as List).cast<int>().toSet()
                : const {},
          );
        }
        textMap = builder.build();
      }
      trace?.mark('text_map');
      final converted = _result(result, statisticsOnly, textMap: textMap);
      trace?.mark('dart_models');
      return converted;
    } catch (error) {
      trace?.finish(status: error.runtimeType.toString());
      rethrow;
    } finally {
      native.close();
      trace?.finish();
    }
  }

  /// 只批量做目录所需的精确统计；最多四个工作线程，顺序由输入决定。
  static List<XhtmlBlocks> statisticsBatch(
    List<String> sources,
    List<String> paths,
    ImageResolver resolver, {
    ImportTiming? timing,
    List<Uint8List>? rawSources,
    bool allowRemoteImages = true,
    Set<String>? remoteCatalog,
    void Function(String, List<dynamic>, List<dynamic>?)? onStyleSources,
    bool statisticsOnly = true,
    bool legacyMobi = false,
    Map<String, List<String>> tocFragments = const {},
    Map<String, Map<String, double?>>? tocPositions,
    Map<String, Map<String, double>>? tocHeadings,

    /// 每章实际使用的样式（可选）。颜色／字号只影响显示、不改变正文长度，
    /// 统计默认不需要；保留参数供需要统计块样式的场景使用。
    Map<String, BookStyles> stylesByPath = const {},
  }) {
    NativeHtmlBatch open() => rawSources == null
        ? NativeHtmlBatch(sources)
        : NativeHtmlBatch.bytes(rawSources);
    final batch = timing?.detail('native_html_parse_batch', open) ?? open();
    try {
      final refs =
          timing?.detail(
            'native_references_transfer',
            () => batch.references,
          ) ??
          batch.references;
      List<Map<String, Object>> metadata() => [
        for (var i = 0; i < paths.length; i++)
          _metadata(
            (refs[i] as Map).cast<String, dynamic>(),
            paths[i],
            resolver,
            allowRemote: allowRemoteImages && !legacyMobi,
            catalog: remoteCatalog,
          ),
      ];
      final input = timing?.detail('resource_metadata', metadata) ?? metadata();
      for (var i = 0; i < paths.length; i++) {
        if (legacyMobi) input[i]['legacyMobi'] = true;
        if (onStyleSources != null) {
          onStyleSources(
            paths[i],
            (refs[i] as Map)['css'] as List? ?? const [],
            (refs[i] as Map)['opening'] as List?,
          );
        }
        final fragments = tocFragments[paths[i]];
        if (fragments != null && fragments.isNotEmpty) {
          input[i]['anchors'] = anchorCandidates(fragments).toList();
        }
        final styles = stylesByPath[paths[i]];
        if (styles != null && !styles.isEmpty) {
          input[i]['styles'] = styles.toJson();
        }
      }
      final results =
          timing?.detail(
            'native_statistics_transfer',
            () => batch.convert(input, statisticsOnly: statisticsOnly),
          ) ??
          batch.convert(input, statisticsOnly: statisticsOnly);
      for (var i = 0; i < paths.length; i++) {
        final raw = (results[i] as Map)['tocPositions'];
        if (raw == null) continue;
        final positions = decodeAnchorPositions(
          (raw as Map).cast<String, dynamic>(),
          tocFragments[paths[i]]!,
        );
        if (positions != null) tocPositions?[paths[i]] = positions;
        final converted = results[i] as Map;
        final length = converted['length'] as int;
        final headings = <String, double>{};
        for (final heading in converted['tocHeadings'] as List? ?? []) {
          final text = (heading[0] as String).trim();
          final fraction = length == 0 ? 0.0 : (heading[1] as int) / length;
          headings.putIfAbsent(text, () => fraction);
          headings.putIfAbsent(tocHeadingWithoutNumber(text), () => fraction);
        }
        // An empty map also proves that the complete standard chapter contains
        // no matching heading; do not reread it to repeat a known failed lookup.
        tocHeadings?[paths[i]] = headings;
      }
      return [
        for (final result in results)
          // 即使为位置匹配返回正文块，目录统计仍使用原生统计口径。
          _result((result as Map).cast<String, dynamic>(), true),
      ];
    } finally {
      if (timing != null) {
        for (final entry in batch.timings.entries) {
          if (entry.key.endsWith('_bytes')) {
            timing.count(entry.key, entry.value as int);
          } else {
            timing.recordDetail(entry.key, entry.value as int);
          }
        }
      }
      batch.close();
    }
  }
}

Map<String, Object> _metadata(
  Map<String, dynamic> refs,
  String base,
  ImageResolver resolve, {
  bool allowRemote = true,
  Set<String>? catalog,
}) {
  final images = <String, Object>{}, links = <String, Object>{};
  for (final src in refs['images'] as List) {
    if (images.containsKey(src)) continue;
    final raw = src as String;
    final remote = allowRemote ? RemotePicture.address(raw) : null;
    if (remote != null) {
      catalog?.add(remote.toString());
      images[src] = {
        'resource': RemotePicture.resource(remote),
        'width': 640,
        'height': 480,
      };
      continue;
    }
    final path = resolveEntryPath(base, raw);
    final image = path == null ? null : resolve(path);
    if (image != null) {
      images[src] = {
        'resource': image.resourcePath,
        'width': image.width,
        'height': image.height,
        if (image.svgRatioOnly == true) 'svgRatioOnly': true,
      };
    }
  }
  for (final href in refs['links'] as List) {
    // 锚点写在路径里会让 resolveEntryPath 把 '#frag' 当成文件名的一部分，
    // 这里只解析文件部分；锚点由转换器从 href 里单独取。
    final raw = href as String;
    final hash = raw.indexOf('#');
    final file = hash < 0 ? raw : raw.substring(0, hash);
    // 只有锚点（`#fn1`）时目标就是本章
    final path = file.isEmpty ? base : resolveEntryPath(base, file);
    if (path != null) links[href] = path;
  }
  return {'images': images, 'links': links};
}

XhtmlBlocks _result(
  Map<String, dynamic> result,
  bool stats, {
  DomTextMap? textMap,
}) {
  var heading = (result['heading'] as String?)?.trim();
  if (heading != null && heading.length > 60) {
    heading = heading.substring(0, 60);
  }
  return XhtmlBlocks(
    blocks: [
      for (final b in result['blocks'] as List)
        ContentBlock.fromJson((b as Map).cast<String, Object?>()),
    ],
    headingTitle: heading,
    warnings: (result['warnings'] as List).cast<String>().toSet(),
    textMap: textMap,
    tables: [
      for (final t in result['tables'] as List)
        ContentTable.fromJson((t as Map).cast<String, dynamic>()),
    ],
    statisticsLength: stats ? result['length'] as int : null,
    statisticsSingleImage: result['singleImage'] as String?,
    // Rust 在转换时算好的样式表（批次 C）；统计路径不带它。
    stylesJson: result['styles'] is Map
        ? (result['styles'] as Map).cast<String, Object?>()
        : null,
    displaySourceJson: result['displaySource'] is Map
        ? (result['displaySource'] as Map).cast<String, Object?>()
        : null,
    cssTrace: (result['cssTrace'] as Map?)?.cast<String, Object?>(),
  );
}
