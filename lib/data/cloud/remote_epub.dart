import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;

import '../../engine/parsers/epub/prepared_publication.dart';
import '../../engine/parsers/epub/publication_spread_chapters.dart';

import '../../core/diagnostics/cloud_opening_trace.dart';
import '../services/book_remote_pictures.dart';
import '../../domain/services/chapter_sections.dart';
import '../../domain/services/toc_entry_index.dart';
import '../../engine/layout/book_background.dart';
import '../../engine/parsers/epub/epub_opening_direction.dart';
import '../../engine/parsers/epub/publication_section_slices.dart';
import '../../engine/parsers/epub/publication_section_import.dart';
import '../../engine/parsers/epub/publication_section_store.dart';
import '../../engine/parsers/epub/publication_svg.dart';
import '../../core/io/source_fingerprint.dart';
import '../services/book_source_path.dart';
import '../../domain/models/book_document.dart';
import '../../domain/services/content_session.dart';
import '../../domain/services/publication_file.dart';
import 'publication_anchor_index.dart';
import '../../engine/normalization/text_decoding.dart';
import '../../engine/parsers/epub/epub_archive.dart';
import '../../engine/parsers/epub/epub_package.dart';
import '../../engine/parsers/epub/epub_parser.dart';
import '../../engine/parsers/epub/toc_cover_groups.dart';
import '../../engine/parsers/epub/toc_target_recovery.dart';
import '../../engine/parsers/epub/font_deobfuscator.dart';
import '../../engine/parsers/epub/footnote_typography.dart';
import '../../engine/parsers/epub/image_sniff.dart';
import '../../engine/parsers/epub/xhtml_blocks.dart';
import 'remote_archive.dart';
import 'webdav.dart';

part 'remote_epub_index.dart';
part 'remote_epub_resources.dart';
part 'remote_epub_sections.dart';

/// 给本地 EPUB 解析器提供目录和已经取回的控制文件，不预读其余正文。
class _Entries implements PublicationEntries {
  _Entries(this.sizes);
  @override
  final Map<String, int> sizes;
  final loaded = <String, Uint8List>{};
  @override
  Uint8List readBytes(String path) => loaded[path]!;
  @override
  void close() => loaded.clear();
}

class RemoteEpub {
  RemoteEpub._(this.zip, this.sizes, this.spine, this.vertical, this.folder);
  final RemoteZip zip;
  final Map<String, int> sizes;
  final List<String> spine;

  // 使用 ZIP 目录里的未压缩长度，避免为估算进度先读取全书。图片不按文件体积算页数。
  int progressWeight(int index) {
    if (fullIndex case final complete?) {
      return complete.chapters[index].textLength;
    }
    final path = spine[index];
    if (fixedLayout || !_package.spine[index].isXhtml) return 1;
    final length = sizes[path] ?? 0;
    return length > 0 ? length : 1;
  }

  String get title => _package.title;
  String get author => _package.author;
  final bool vertical;
  bool _followBookDirection = true;
  bool get followBookDirection => _followBookDirection;
  set followBookDirection(bool value) {
    if (_followBookDirection == value) return;
    _followBookDirection = value;
    _deferred.removeWhere((i, _) => i < openingProbeLimit);
    for (final path in spine.take(openingProbeLimit)) {
      _sectionJobs.remove(path);
    }
  }

  Future<int>? _opening;
  late final _media = {
    for (final item in _package.manifest.values) item.entryPath: item.mediaType,
  };
  late final pictureCatalog = RemotePictureCatalog(switch (zip.file) {
    RangeFile(:final cacheKey) when cacheKey != null => cacheKey,
    _ => cloudKey(folder.path),
  });
  final _sectionJobs = <String, Future<ChapterSections?>>{};
  Map<String, List<TocTitleRef>> _titles = const {};
  final _drafts = Expando<PublicationDraft>();
  final _deferred = <int, Future<ChapterContent>>{};
  final _imageSizes = <String, List<int>>{};
  final _loadingPictures = <String, Future<ResolvedImage>>{};
  late final bool fixedLayout;
  final Directory folder;
  final names = <int, String>{};
  final _styles = <String, String>{};
  late final String _opf, _identifier;
  Future<EpubFontDeobfuscator>? _fontMap;
  final _pictures = <String, ResolvedImage>{};
  String label(int index) =>
      fullIndex?.chapters[index].title ??
      names[index] ??
      (spine[index] == _nav ? '目录' : '正文');
  late final EpubPackage _package;
  RemoteEpubIndex? fullIndex;
  Future<List<RawTocEntry>>? _rawNavigation;
  String? _nav, _ncx;
  Future<List<TocNode>>? _navigation;
  final _fragments = <int, Set<String>>{};
  final _positions = PublicationAnchorIndex();

  void register(int i, String? fragment) {
    if (fragment != null && fragment.isNotEmpty) {
      (_fragments[i] ??= {}).add(fragment);
    }
  }

  Future<Map<String, BodyAnchor>> pointsFor(int i) => _positions.forChapter(
    i,
    _fragments[i] ?? const <String>{},
    (index) => _convert(index, deferImages: true),
  );

  Map<String, Map<String, double?>> get anchorPositions {
    final current = _positions.fractions((i) => spine[i]);
    final indexed = fullIndex?.tocPositions;
    if (indexed == null || indexed.isEmpty) return current;
    return {
      ...indexed,
      for (final e in current.entries) e.key: {...?indexed[e.key], ...e.value},
    };
  }

  final _documents = <String, Future<String>>{};
  Future<String?> document(int index) => documentAt(spine[index]);

  // 注释文档可以不在正常翻页顺序中。只取已在目录中验证的目标，不访问外部 URL。
  Future<String?> documentAt(String path) async {
    if (!sizes.containsKey(path) || DavEntry(path).image) return null;
    final work =
        _documents.remove(path) ??
        zip.entry(path).then((bytes) => decodeTextBytes(bytes));
    _documents[path] = work;
    if (_documents.length > 4) _documents.remove(_documents.keys.first);
    try {
      return await work;
    } catch (_) {
      if (identical(_documents[path], work)) _documents.remove(path);
      rethrow;
    }
  }

  // 复用本地解析器对 EPUB 2/3、guide 及文件名的判断。封面页有时只有一张内嵌位图。
  Future<Uint8List?> cover() async {
    final candidates = {..._package.coverEntries, spine.first};
    for (final name in candidates.where(sizes.containsKey)) {
      if (sizes[name]! > 32 * 1024 * 1024) continue;
      final data = await zip.entry(name);
      if (sniffBitmapSize(data) != null) return data;
      if (data.length > 2 * 1024 * 1024 || DavEntry(name).image) continue;
      final doc = html.parse(decodeTextBytes(data));
      final images = doc.querySelectorAll('img,image');
      if (images.isEmpty ||
          (name == spine.first &&
              images.length != 1 &&
              !name.toLowerCase().contains('cover'))) {
        continue;
      }
      final attrs = images.first.attributes;
      final src = attrs['src'] ?? attrs['href'] ?? attrs['xlink:href'];
      final path = src == null ? null : resolveEntryPath(name, src);
      if (path == null ||
          !sizes.containsKey(path) ||
          sizes[path]! > 32 * 1024 * 1024) {
        continue;
      }
      final bytes = await zip.entry(path);
      if (sniffBitmapSize(bytes) != null) return bytes;
    }
    return null;
  }

  Future<List<TocNode>> navigation() async {
    if (fullIndex case final complete?) return complete.toc;
    try {
      final nodes = await (_navigation ??= _readNavigation());
      return fullIndex?.toc ?? nodes;
    } on CloudError catch (error) {
      _navigation = null;
      if (error == changedFile) rethrow;
      return fullIndex?.toc ?? [];
    }
  }

  Future<List<TocNode>> _readNavigation() async {
    final byPath = {for (final (i, path) in spine.indexed) path: i};
    final named = <int>{};
    TocNode convert(RawTocEntry entry) {
      final index = byPath[entry.href];
      if (index != null) register(index, entry.fragment);
      if (index != null && entry.title.trim().isNotEmpty && named.add(index)) {
        names[index] = entry.title.trim();
      }
      return TocNode(
        title: entry.title,
        chapterId: entry.href,
        fragment: entry.fragment,
        children: entry.children.map(convert).toList(),
      );
    }

    final entries = await _rawToc();
    final nodes = availableTocEntries(entries, byPath.containsKey);
    final result = nodes.map(convert).toList();
    if (fullIndex == null) _titles = collectTocTitles(result);
    return result;
  }

  Future<List<RawTocEntry>> _rawToc() async {
    final pending = _rawNavigation ??= _loadToc();
    try {
      return await pending;
    } catch (_) {
      if (identical(pending, _rawNavigation)) _rawNavigation = null;
      rethrow;
    }
  }

  // 保留标为辅助页的分册封面，完整扫描时还要用它判断分册边界。
  Future<List<RawTocEntry>> _loadToc() async {
    CloudError? failed;
    for (final path in [_nav, _ncx].whereType<String>()) {
      if (!sizes.containsKey(path)) continue;
      try {
        CloudOpeningTrace.mark('toc');
        final text = decodeTextBytes(await zip.entry(path));
        CloudOpeningTrace.mark('toc-ready');
        final entries = path == _nav
            ? parseNavDocument(text, path)
            : parseNcxDocument(text, path);
        final nodes = availableTocEntries(entries, sizes.containsKey);
        if (nodes.isNotEmpty) return nodes;
      } on FormatException {
        continue;
      } on CloudError catch (error) {
        if (error == changedFile) rethrow;
        // 一个目录条目损坏时仍可使用另一份目录；请求全部失败时不持久化空目录。
        failed = error;
      }
    }
    if (failed != null) throw failed;
    return [];
  }

  final _resources = <String, String>{};
  String resolve(String key) => _resources[key] ?? '';

  static Future<RemoteEpub> open(RemoteZip zip, Directory folder) async {
    final entries = _Entries(zip.index.sizes);
    final archive = EpubArchive.entries(entries);
    const container = 'META-INF/container.xml';
    entries.loaded[container] = await zip.entry(container);
    CloudOpeningTrace.mark('container');
    final opf = EpubPackage.readOpfPath(archive);
    final bytes = await zip.entry(opf);
    entries.loaded[opf] = bytes;
    final package = EpubPackage.parse(archive, opf, allowBitmapSpine: true);
    final spine = [for (final item in package.spine) item.entryPath];
    await folder.create(recursive: true);
    archive.close();
    return RemoteEpub._(
        zip,
        entries.sizes,
        spine,
        package.primaryVertical,
        folder,
      )
      ..fixedLayout = package.fixedLayout
      .._package = package
      .._opf = opf
      .._identifier = package.uniqueIdentifier
      .._nav = package.navItem?.entryPath
      .._ncx = package.ncxItem?.entryPath;
  }

  Future<EpubFontDeobfuscator> _readFontMap() async {
    const path = 'META-INF/encryption.xml';
    if (!sizes.containsKey(path)) return EpubFontDeobfuscator.empty;
    try {
      return EpubFontDeobfuscator.parse(
        decodeTextBytes(await zip.entry(path)),
        opfPath: _opf,
        exists: sizes.containsKey,
      );
    } catch (_) {
      _fontMap = null;
      rethrow;
    }
  }

  // 只接受归档内的条目。由简化排版根据当前章实际使用的字族调用，
  // 普通字体模式、只看封面和浏览目录都不会发起字体请求。
  Future<({Uint8List bytes, String digest})?> fontResource(
    String entry, {
    required void Function() onAbsent,
  }) async {
    final length = sizes[entry];
    if (length == null ||
        normalizeEntryPath(entry) != entry ||
        spine.contains(entry) ||
        length > EpubArchive.maxEntryBytes) {
      onAbsent();
      return null;
    }
    final fonts = await (_fontMap ??= _readFontMap());
    final raw = await zip.entry(entry);
    final bytes = fonts.algorithmOf(entry) == null
        ? raw
        : fonts.deobfuscate(entry, raw, _identifier).bytes;
    final digest = await publicationFontDigest(bytes);
    CloudOpeningTrace.mark('font', length);
    return (bytes: bytes, digest: digest);
  }

  // 脚注可能位于未打开的章节。只取样式依赖，不为了弹出脚注下载整章图片。
  Future<StyledFootnote?> styledFootnote(
    String path,
    String fragment,
    String? numberedNote,
    FootnoteEnvironment env,
  ) async {
    final source = await documentAt(path);
    if (source == null) return null;
    final refs = await _references(source, path);
    final css = await _styleSheets(refs.styles);
    return _note(source, path, fragment, numberedNote, env, css);
  }

  static Future<StyledFootnote> _note(
    String source,
    String path,
    String fragment,
    String? numberedNote,
    FootnoteEnvironment env,
    Map<String, String> css,
  ) => Isolate.run(
    () => readStyledFootnote(
      source,
      path,
      fragment,
      numberedNote,
      env,
      (name) => css[name],
    ),
  );

  Future<Map<String, String>> _styleSheets(Set<String> todo) async {
    final css = <String, String>{};
    var total = 0;
    while (todo.isNotEmpty) {
      final entry = todo.first;
      todo.remove(entry);
      if (css.containsKey(entry) || !sizes.containsKey(entry)) continue;
      total += sizes[entry]!;
      if (total > EpubArchive.maxEntryBytes) throw const CloudError('章节样式过大');
      final style = _styles[entry] ??= decodeTextBytes(await zip.entry(entry));
      css[entry] = style;
      todo.addAll(importedStyleSheets(entry, style));
    }
    return css;
  }

  Future<ChapterContent> chapter(int index, {bool deferImages = false}) async {
    final previous = _deferred.remove(index);
    if (!deferImages) {
      if (previous == null) return _convert(index, deferImages: false);
      // 估计是长章，实读却无需切节。沿用上一次的转换，只为整章补齐资源。
      return _withImages(await previous);
    }
    final pending = previous ?? _convert(index, deferImages: true);
    _deferred[index] = pending;
    if (_deferred.length > 2) _deferred.remove(_deferred.keys.first);
    try {
      return await pending;
    } catch (_) {
      if (identical(_deferred[index], pending)) _deferred.remove(index);
      rethrow;
    }
  }

  Future<ChapterContent> _convert(
    int index, {
    required bool deferImages,
  }) async {
    final path = spine[index];
    CloudOpeningTrace.mark('body', index);
    if (!_package.spine[index].isXhtml) {
      final image = await _picture(path);
      return withPublicationSpreadChapters(
        ChapterContent(chapterId: path, blocks: [image.pageBlock()]),
        const [],
        fixedLayout: fixedLayout,
      );
    }
    final source = (await document(index))!;
    CloudOpeningTrace.mark('html', index, sizes[path]);
    final refs = await _references(source, path);
    final css = await _styleSheets(refs.styles);
    final images = deferImages
        ? {
            for (final entry in refs.images)
              if (sizes.containsKey(entry) &&
                  publicationImageEntry(entry, _media[entry]))
                entry:
                    _pictures[entry] ??
                    ResolvedImage(
                      resourcePath: 'res/$entry',
                      width: -1,
                      height: -1,
                    ),
          }
        : await _prepareImages(refs.images);
    CloudOpeningTrace.mark('resources', index);
    // 正文与锚点必须看到同一批真实可用的图片和外部样式。目录未到时不等它。
    final fragments = _fragments[index]?.toSet() ?? const <String>{};
    final converted = await preparedPublicationChapter(
      fragments: fragments,
      titles: _titles[path] ?? const [],
      htmlBytes: sizes[path]!,
      sectionIdentity: !fixedLayout && sizes[path]! >= publicationSectionMinText
          ? pictureCatalog.digest
          : null,
      coverEntries: _package.coverEntries,
      ordinal: index,
      title: fullIndex?.chapters[index].title ?? names[index],
      source: source,
      path: path,
      chapterId: path,
      images: images,
      css: css,
      fixedLayout: fixedLayout,
    );
    final content = converted.content;
    if (converted.draft case final draft?) _drafts[content] = draft;
    final display = content.displaySourceJson;
    // 此时整章还未发布。只在当前章确实可能借用正文方向时才补读后续证据。
    if (display != null &&
        index < openingProbeLimit &&
        openingCandidate(index, content.textLength)) {
      if (!probeOpeningDirection(_package) ||
          !openingPage(path, content.blocks, content.textLength)) {
        display['openingVertical'] = false;
      } else if (followBookDirection) {
        display['openingVertical'] =
            index < await (_opening ??= _probeDirection());
      }
    }
    if (display?['backgroundResources'] case final List resources) {
      final backgrounds = [
        for (final key in resources.whereType<String>())
          if (key.startsWith('res/') && sizes.containsKey(key.substring(4)))
            key,
      ];
      display!['backgroundResources'] = backgrounds;
      if (!deferImages) {
        await _prepareImages(backgrounds.map((key) => key.substring(4)));
      }
    }
    pictureCatalog.add(converted.remotePictures);
    _positions.record(index, fragments, converted.anchors);
    CloudOpeningTrace.mark('converted', index);
    if (converted.title?.isNotEmpty == true) names[index] ??= converted.title!;
    return content;
  }

  static Future<({Set<String> images, Set<String> styles})> _references(
    String source,
    String path,
  ) => Isolate.run(() => XhtmlBlockBuilder.dependencies(source, path));

  Future<ChapterSections?> sections(
    Chapter chapter,
    Future<ChapterContent> Function() load,
  ) => _sections(chapter, load);
}
