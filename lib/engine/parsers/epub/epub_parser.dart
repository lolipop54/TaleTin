/// EPUB 解析适配器：输出与 TXT 相同的 [BookDocument]。
///
/// 流程：容器 → OPF → 目录（nav / NCX）→ 逐章 XHTML 转块 → 封面与资源落盘
/// → 章节文件与目录树（设计文档 6.1/6.2）。
///
/// 产物全部写入 [ParseRequest.workDir]（提交前的暂存目录），不触碰书架。
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:direct_read_rust/direct_read_rust.dart';

import 'dart:convert';
import 'dart:typed_data';

import '../../../core/diagnostics/import_timing.dart';
import '../../../core/errors/import_error.dart';
import '../../../core/io/source_fingerprint.dart';
import '../../../core/io/source_digest.dart';
import '../../../core/io/publication_cache_path.dart';
import '../../../domain/models/book.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/source_content_index.dart';
import '../../../domain/services/book_parser.dart';
import '../../../domain/services/toc_entry_index.dart';
import 'epub_archive.dart';
import 'epub_package.dart';
import 'epub_opening_direction.dart';
import 'publication_style_tree.dart';
import 'publication_section_import.dart';
import 'epub_source_reader.dart';
import 'kindle_toc_positions.dart';
import 'image_sniff.dart';
import 'xhtml_blocks.dart';
import '../../normalization/source_position_matcher.dart';
import '../../normalization/text_decoding.dart';
import 'toc_target_recovery.dart';
import 'toc_cover_groups.dart';
import '../mobi/kindle_indent_toc.dart';
import '../mobi/mobi_html_toc.dart';

part 'epub_parser_toc.dart';

class EpubParser {
  const EpubParser();

  /// 兼容性提示：写入清单并直接展示给读者
  static const String warningContainer = '文件容器不完全符合 EPUB 规范';
  static const String warningNoToc = '未找到目录，已按正文顺序平铺章节';

  /// 固定版式（漫画类多见）：不是重排书，只能按单页图片顺排显示
  static const String warningFixedLayout = '固定版式书籍，按单页图片顺排显示';

  /// 书名取文件名（去掉扩展名），不用 OPF 里的 `dc:title`。
  ///
  /// 依据（2026-09-20）：`dc:title` 由制作工具写入，实测见过书名号只写一半的
  /// （例如文件名叫《骑士的血脉》（实体精校版）.epub，元数据却是「骑士的血脉》（实体精校版）」），
  /// 显示出来就是个落单的书名号。文件名是用户自己给的那份，更可控。
  /// 仅当文件名取不出内容时才退回元数据。
  static String _titleFromFileName(String displayName, String metaTitle) {
    final name = p.basenameWithoutExtension(displayName).trim();
    return name.isEmpty ? metaTitle : name;
  }

  Future<BookDocument> parse(
    ParseRequest request, {
    required ParseProgress onProgress,
    required bool Function() isCancelled,
    ParseCover? onCover,
    String? publicationDirectory,
    Future<String>? pendingDigest,
    Map<String, String> publicationDigests = const {},
    EpubArchive? entryArchive,
    // 只生成在线索引时不预写全书分节，正文按实际阅读章节准备。
    bool prepareReadingSections = true,
    Map<String, Object> mobiIndex = const {},
    int? tocRevision,
  }) async {
    final revision =
        tocRevision ??
        (request.format.isMobi ? kKindleSingleAnchorRevision : kTocRevision);
    final timing = traceImportPerf ? ImportTiming('epub_parser') : null;
    var chapterBytes = 0;
    var chapterCount = 0;
    final archive =
        entryArchive ??
        (publicationDirectory == null
            ? EpubArchive.open(request.sourcePath)
            : EpubArchive.directory(publicationDirectory));
    final matches = SourcePositionMatcher(request.locationAnchors);
    archive.importTiming = timing;
    PublicationStyleTree? styleTree;
    timing?.mark('zip_open');
    try {
      final opfPath = EpubPackage.readOpfPath(archive);
      final package = EpubPackage.parse(
        archive,
        opfPath,
        allowBitmapSpine:
            request.format == BookFormat.epub &&
            !request.preserveLegacyChapterBoundaries,
      );
      final workDir = request.workDir;
      final resourceDir = p.join(workDir, 'res');

      final warnings = <String>{};
      if (!_mimetypeLooksValid(archive)) warnings.add(warningContainer);
      // 固定版式（漫画类）不做重排，只按单页图片顺排：先说清楚，别让读者
      // 以为是排版出错（设计文档 6.2 格式兼容矩阵）
      if (package.fixedLayout) warnings.add(warningFixedLayout);

      // 归档内图片的 media-type，用于过滤 img 指向的非图片资源
      final mediaTypes = {
        for (final item in package.manifest.values)
          item.entryPath: item.mediaType,
      };
      timing?.mark('package_metadata');
      final imageCache = <String, ResolvedImage>{};
      final imagePages = <String>{};
      final remotePictures = request.format == BookFormat.epub
          ? <String>{}
          : null;
      var deferredImageBytes = 0;

      ResolvedImage? resolveImage(String entryPath) {
        final cached = imageCache[entryPath];
        if (cached != null) return cached;
        final mediaType = mediaTypes[entryPath];
        if (!publicationImageEntry(entryPath, mediaType) &&
            !imagePages.contains(entryPath)) {
          return null;
        }
        if (!archive.contains(entryPath)) return null;
        // 统计只需知道图片块存在。封面仍立即提取，其余图片在实际读章时落盘。
        if (request.indexedContent &&
            entryPath != package.coverItem?.entryPath) {
          final bytes = archive.find(entryPath)!.size;
          if (bytes > EpubArchive.maxEntryBytes) {
            throw ImportFailure(
              ImportErrorCode.unsafeArchive,
              '单条图片声明过大：$entryPath',
            );
          }
          deferredImageBytes += bytes;
          if (deferredImageBytes > archive.maxTotalBytes) {
            throw const ImportFailure(
              ImportErrorCode.unsafeArchive,
              '图片声明总大小超过上限',
            );
          }
          final resolved = ResolvedImage(
            resourcePath: 'res/$entryPath',
            width: -1,
            height: -1,
          );
          imageCache[entryPath] = resolved;
          return resolved;
        }
        final bytes = archive.readBytes(entryPath);
        if (entryPath == package.coverItem?.entryPath) onCover?.call(bytes);
        final size = sniffImageSize(bytes);
        final target = p.join(resourceDir, publicationCachePath(entryPath));
        File(target).parent.createSync(recursive: true);
        File(target).writeAsBytesSync(bytes, flush: false);
        final resolved = ResolvedImage(
          resourcePath: 'res/$entryPath',
          width: size.width,
          height: size.height,
          svgRatioOnly: size.svgRatioOnly,
        );
        imageCache[entryPath] = resolved;
        return resolved;
      }

      // 先发布封面，再处理正文；字节随任务回传，不依赖稍后移动的暂存路径。
      final coverItem = package.coverItem;
      final cover = coverItem == null
          ? null
          : resolveImage(coverItem.entryPath);
      timing?.mark('cover');

      // 目录先行：章节标题优先取目录标题
      final tocTitles = <String, String>{};
      final navigationDocuments = <String, String>{};
      var (rawToc, _) = _readRawToc(
        archive,
        package,
        tocTitles,
        navigationDocuments: navigationDocuments,
        restoreKindleIndent:
            request.format.isMobi && revision >= kKindleTocRecoveryRevision,
      );
      timing?.mark('navigation_read');
      final tocRecovery = TocTargetRecovery(rawToc);
      if (rawToc.isEmpty) warnings.add(warningNoToc);

      // 单条目录也可能指向章中。沿用统计正文时已经打开的文档，
      // 避免首次开书时再逐章解析。核验旧版 Kindle 备份仍使用旧规则。
      final prepareSingleAnchors =
          request.format == BookFormat.epub ||
          (request.format.isMobi && revision >= kKindleSingleAnchorRevision);
      final tocFragments = publicationTocFragments(
        rawToc,
        includeSingle: prepareSingleAnchors,
      );
      final tocPositions = <String, Map<String, double?>>{};
      final tocHeadings = <String, Map<String, double>>{};
      // 样式文件按需读取并缓存：同一本书的章节共用同一份文本。
      final styleTexts = <String, String>{};
      String? resolveCssText(String path) {
        final cached = styleTexts[path];
        if (cached != null) return cached;
        try {
          if (!archive.contains(path)) return null;
          return styleTexts[path] = archive.readText(path);
        } on Object {
          return null;
        }
      }

      // 统计 XHTML 时按引用建树，公共 CSS 和导入链在本书内去重。
      if (request.indexedContent &&
          request.format == BookFormat.epub &&
          publicationCssMode != 'legacy') {
        styleTree = PublicationStyleTree(resolveCssText, timing: timing);
      }
      // 实际由 XhtmlBlockBuilder 按章收集本章真正引用的文件与 @import，避免每次
      // 转换都把整本书的样式表塞进元数据。
      final chapters = <Chapter>[];
      final coverPaths = <String>{};
      final coverEntries = package.coverEntries;
      final verticalOpening = request.format == BookFormat.epub
          ? verticalOpeningCount(archive, package)
          : null;
      final sources = <String, List<Object>>{};
      final spineHrefs = <String, String>{};
      final total = package.spine.length;
      var shownPercent = -1;
      var nextStatistic = 0;
      var preparedStatistics = <XhtmlBlocks>[];
      // 只有新建 Kindle 直接读取索引才带 mobiIndex。备份核验和旧书不暂存正文。
      final sectionSources =
          mobiIndex.isNotEmpty &&
              request.format.isMobi &&
              request.indexedContent &&
              !package.fixedLayout &&
              ProcessingFeatures.rawHtml &&
              archive.supportsBatchRead
          ? KindleSectionSources()
          : null;
      for (var index = 0; index < total; index++) {
        if (isCancelled()) throw const ImportFailure(ImportErrorCode.cancelled);
        final item = package.spine[index];
        final chapterId = epubChapterId(index, item.entryPath);
        spineHrefs[item.entryPath] = chapterId;

        final builder = XhtmlBlockBuilder(
          allowRemoteImages: remotePictures != null,
          remoteCatalog: remotePictures,
          legacyMobi: archive.legacyMobi,
          basePath: item.entryPath,
          resolveImage: resolveImage,
          containsResource: archive.contains,
          importTiming: timing,
          styleTextResolver: resolveCssText,
          buildTextMap: false,
          statisticsOnly: request.indexedContent,
        );
        timing?.mark('chapter_setup');
        final XhtmlBlocks result;
        if (!item.isXhtml) {
          // OPF 已核对条目存在。和正文插图一样只登记来源，阅读时再取原图。
          imagePages.add(item.entryPath);
          final image = resolveImage(item.entryPath)!;
          result = XhtmlBlocks(
            blocks: [image.pageBlock()],
            headingTitle: null,
            warnings: const {},
          );
        } else if (request.indexedContent) {
          if (nextStatistic == preparedStatistics.length) {
            nextStatistic = 0;
            final texts = <String>[], paths = <String>[];
            final rawSources = <Uint8List>[];
            final rawHtml = ProcessingFeatures.rawHtml;
            final batchRead = rawHtml && archive.supportsBatchRead;
            final sectionSizes = sectionSources == null ? null : <int?>[];
            var characters = 0;
            // 小批并行，避免把所有章节及 DOM 同时保留在内存里。
            // 单个较大的章节照常解析，其余每批最多 16 章／约 512 Ki 字符。
            for (var at = index; at < total && paths.length < 16; at++) {
              // 批次只统计 XHTML。图片在外层依次交付，不切断文字批次，也不占用统计结果。
              if (!package.spine[at].isXhtml) continue;
              final path = package.spine[at].entryPath;
              // MOBI在同一小批中并行整理HTML；原书单章读取入口保持原样。
              // 批量阶段先按来源声明大小限量，真实输出仍由归档逐项核对。
              if (batchRead) {
                paths.add(path);
                final size = archive.find(path)!.size;
                sectionSizes?.add(size);
                characters += size;
                if (characters >= 512 * 1024) break;
                continue;
              }
              final navigation = navigationDocuments.remove(path);
              if (rawHtml) {
                final source = navigation == null
                    ? archive.readBytes(path)
                    : utf8.encode(navigation);
                rawSources.add(source);
                // Bound raw input to 512 KiB. A single large chapter still works.
                characters += source.length;
              } else {
                final source = navigation ?? archive.readText(path);
                texts.add(source);
                characters += source.length;
              }
              paths.add(path);
              if (characters >= 512 * 1024) break;
            }
            if (batchRead) {
              final needed = [
                for (final path in paths)
                  if (!navigationDocuments.containsKey(path)) path,
              ];
              final prepared = archive.readBytesBatch(needed);
              var at = 0;
              for (final path in paths) {
                final navigation = navigationDocuments.remove(path);
                // 目录正文可能经过文本解码和重新编码，不能替代原条目。
                if (navigation != null) sectionSizes?[rawSources.length] = null;
                rawSources.add(
                  navigation == null
                      ? prepared[at++]
                      : Uint8List.fromList(utf8.encode(navigation)),
                );
              }
            }
            timing?.mark('chapter_read_decode');
            if (tocRecovery.needed) {
              for (var at = 0; at < paths.length; at++) {
                tocRecovery.record(
                  paths[at],
                  rawHtml ? decodeTextBytes(rawSources[at]) : texts[at],
                );
              }
            }
            preparedStatistics = XhtmlBlockBuilder.statisticsBatch(
              texts,
              paths,
              resolveImage,
              allowRemoteImages: remotePictures != null,
              remoteCatalog: remotePictures,
              timing: timing,
              legacyMobi: archive.legacyMobi,
              rawSources: rawHtml ? rawSources : null,
              onStyleSources: styleTree?.chapter,
              statisticsOnly: matches.isEmpty,
              tocFragments: tocFragments,
              tocPositions: tocPositions,
              tocHeadings: tocHeadings,
            );
            if (sectionSources != null && sectionSizes != null) {
              for (final (at, size) in sectionSizes.indexed) {
                if (size == null) continue;
                sectionSources.retain(
                  paths[at],
                  rawSources[at],
                  preparedStatistics[at].textLength,
                  size,
                );
              }
            }
          }
          result = preparedStatistics[nextStatistic++];
        } else {
          final source =
              navigationDocuments.remove(item.entryPath) ??
              archive.readText(item.entryPath);
          timing?.mark('chapter_read_decode');
          tocRecovery.record(item.entryPath, source);
          result = builder.convert(source);
        }
        timing?.mark('chapter_convert');
        warnings.addAll(result.warnings);
        if (result.singleImagePath != null) coverPaths.add(item.entryPath);

        final title = chapterTitle(
          tocTitles[item.entryPath],
          result,
          package.coverItem?.entryPath,
        );
        final content = ChapterContent(
          chapterId: chapterId,
          blocks: result.blocks,
          tables: result.tables,
          epubDetailsRevision: kEpubDetailsRevision,
          stylesJson: result.stylesJson,
          displaySourceJson: request.format.code == 'epub'
              ? result.displayWithCover(
                  coverEntries,
                  item.entryPath,
                  first: index == 0,
                  openingVertical: openingCandidate(index, result.textLength)
                      ? index < verticalOpening!
                      : null,
                  title: title,
                )
              : result.displaySourceJson,
        );
        if (!matches.isEmpty) matches.add(chapterId, content.blocks);
        final contentPath = 'content/${request.contentVersion}/$chapterId.json';
        timing?.mark('chapter_metadata');
        final bytes = request.indexedContent ? null : content.encode();
        timing?.mark('chapter_json_encode');
        if (bytes != null) {
          File(p.join(workDir, '$chapterId.json'))
              .writeAsBytesSync(bytes, flush: false);
        }
        sources[chapterId] = [item.entryPath];
        timing?.mark('chapter_file_write');
        if (timing != null) {
          chapterBytes += bytes?.length ?? 0;
          chapterCount++;
        }
        chapters.add(
          Chapter(
            id: chapterId,
            ordinal: index,
            title: title,
            contentPath: contentPath,
            textLength: result.textLength,
            href: item.href,
          ),
        );
        timing?.mark('chapter_index');
        final fraction = 0.1 + 0.85 * ((index + 1) / total);
        final percent = (fraction * 100).floor();
        if (percent != shownPercent) {
          shownPercent = percent;
          onProgress(fraction);
        }
        timing?.mark('progress_send');
        // 让取消消息有机会到达后台任务，同时避免逐章向界面发送重复百分比。
        if ((index + 1) % 32 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      if (chapters.isEmpty) {
        throw const ImportFailure(ImportErrorCode.emptyContent);
      }
      if (deferredImageBytes + archive.decodedBytes > archive.maxTotalBytes) {
        throw const ImportFailure(
          ImportErrorCode.unsafeArchive,
          '正文与图片声明总大小超过上限',
        );
      }

      rawToc = tocRecovery.recover(rawToc);
      var tocNodes = buildToc(
        rawToc,
        spineHrefs,
        chapters,
        coverBoundaries: tocBookCoverBoundaries(
          archive,
          package,
          rawToc,
          spineHrefs,
          chapters,
          knownCoverPaths: coverPaths,
        ),
      );
      timing?.mark('toc_build');
      final completeKindlePositions =
          request.format.isMobi && revision >= kKindleTocPositionsRevision;
      if (request.indexedContent &&
          tocRecovery.needed &&
          !completeKindlePositions) {
        // 修复旧目录后，只有新增或改了锚点的正文文件需要重新准备位置。
        final finalTitles = collectTocTitles(tocNodes);
        for (final MapEntry(key: path, value: chapterId)
            in spineHrefs.entries) {
          if (imagePages.contains(path)) continue;
          final titles = finalTitles[chapterId];
          if (titles == null || (!prepareSingleAnchors && titles.length < 2)) {
            continue;
          }
          final fragments = {for (final title in titles) title.anchorId ?? ''};
          if (fragments.every((fragment) => fragment.isEmpty)) continue;
          final original = tocFragments[path];
          if (original != null && fragments.every(original.contains)) {
            tocPositions[path]?.removeWhere(
              (key, _) => !fragments.contains(key),
            );
            continue;
          }
          if (isCancelled()) {
            throw const ImportFailure(ImportErrorCode.cancelled);
          }
          tocPositions.remove(path);
          XhtmlBlockBuilder.statisticsBatch(
            const [],
            [path],
            resolveImage,
            timing: timing,
            legacyMobi: archive.legacyMobi,
            rawSources: [archive.readBytes(path)],
            tocFragments: {path: fragments.toList()},
            tocPositions: tocPositions,
            tocHeadings: tocHeadings,
          );
        }
      }

      final metaTitle = _titleFromFileName(request.displayName, package.title);
      final metaAuthor = package.author;
      String? sourceDigest;
      if (request.indexedContent) {
        sourceDigest =
            await (pendingDigest ?? importFileDigest(request.sourcePath));
      }
      timing?.mark('source_sha256');
      if (styleTree != null && sourceDigest != null) {
        styleTree.save(workDir, sourceDigest);
        timing?.mark('css_tree_write');
      }
      if (revision >= kKindleTocVolumeRevision && request.format.isMobi) {
        tocNodes = restoreMobiTocVolumes(
          archive,
          package,
          tocNodes,
          chapters,
          restoreChildTargets: revision >= kKindleTocChildRevision,
        );
      }
      // 补回的卷内标题可能和已有文章共用一个文件，位置表必须以最终目录为准。
      if (request.indexedContent && completeKindlePositions) {
        completeKindleTocPositions(
          archive,
          tocNodes,
          spineHrefs,
          resolveImage,
          tocPositions,
          tocHeadings,
          includeSingle: prepareSingleAnchors,
          isCancelled: isCancelled,
        );
      }
      if (prepareReadingSections &&
          sourceDigest != null &&
          !package.fixedLayout) {
        await preparePublicationReadingSections(
          archive,
          workDir,
          sourceDigest,
          chapters,
          sources,
          request.format == BookFormat.epub ? coverEntries : null,
          tocNodes,
          tocPositions,
          imageCache.keys.toSet(),
          resolveCssText,
          resolveImage,
          isCancelled,
          sectionSources: sectionSources,
          imagePages: imagePages,
        );
        timing?.mark('epub_reading_sections');
      }
      onProgress(1);
      return BookDocument(
        title: metaTitle,
        author: metaAuthor,
        contentVersion: request.contentVersion,
        chapters: chapters,
        toc: tocNodes,
        coverPath: cover == null
            ? null
            : 'res/${publicationCachePath(coverItem!.entryPath)}',
        coverWidth: cover?.width,
        coverHeight: cover?.height,
        warnings: warnings.toList(),
        tocRevision: revision,
        expandedPageBreakSplits:
            publicationDirectory != null &&
            !request.preserveLegacyChapterBoundaries,
        locationMatches: matches.finish(),
        sourceIndex: request.indexedContent
            ? SourceContentIndex(
                format: request.format.code,
                sourceDigest: sourceDigest!,
                sourceBytes: await File(request.sourcePath).length(),
                sourceStamp: sourceFingerprint(
                  await File(request.sourcePath).stat(),
                ),
                chapters: sources,
                imagePages: imagePages,
                verticalOpeningCount: verticalOpening,
                coverEntries: request.format.code == 'epub'
                    ? coverEntries
                    : null,
                tocPositions: {
                  for (final entry in spineHrefs.entries)
                    if (tocPositions.containsKey(entry.key))
                      entry.value: tocPositions[entry.key]!,
                },
                tocHeadings: {
                  for (final entry in spineHrefs.entries)
                    if (tocHeadings.containsKey(entry.key))
                      entry.value: tocHeadings[entry.key]!,
                },
                publication: publicationDigests,
                mobiIndex: mobiIndex,
                images: {
                  for (final image in imageCache.entries)
                    image.key: image.value.toIndex(),
                },
                remotePictures: remotePictures?.toList(),
              )
            : null,
      );
    } finally {
      timing?.mark('document_build');
      styleTree?.close();
      archive.close();
      timing?.mark('zip_close');
      timing?.report(
        counts: {'chapters': chapterCount, 'chapterJsonBytes': chapterBytes},
      );
    }
  }

  /// 无标题页不编造章号；只在正文确实使用封面资源时标为封面。
  static String chapterTitle(
    String? tocTitle,
    XhtmlBlocks result,
    String? coverPath,
  ) {
    final title = tocTitle?.trim().isNotEmpty == true
        ? tocTitle
        : result.headingTitle;
    if (title != null && title.trim().isNotEmpty) return title;
    final isCover =
        coverPath != null && result.singleImagePath == 'res/$coverPath';
    return isCover ? '封面' : '';
  }

  /// 旧索引未记录标题来源，仅对旧默认章号回查源书，保留真实同名标题。
  static Map<String, String> resolveLegacyTitles(
    String sourcePath,
    List<Chapter> candidates,
  ) {
    final archive = EpubArchive.open(sourcePath);
    try {
      final package = EpubPackage.parse(
        archive,
        EpubPackage.readOpfPath(archive),
      );
      final titles = <String, String>{};
      final navigationDocuments = <String, String>{};
      const EpubParser()._readRawToc(
        archive,
        package,
        titles,
        navigationDocuments: navigationDocuments,
      );
      return {
        for (final chapter in candidates)
          chapter.id: (() {
            final item = package.spine[chapter.ordinal];
            final result =
                XhtmlBlockBuilder(
                  legacyMobi: archive.legacyMobi,
                  basePath: item.entryPath,
                  resolveImage: (path) => ResolvedImage(
                    resourcePath: 'res/$path',
                    width: 1,
                    height: 1,
                  ),
                ).convert(
                  navigationDocuments.remove(item.entryPath) ??
                      archive.readText(item.entryPath),
                );
            return chapterTitle(
              titles[item.entryPath],
              result,
              package.coverItem?.entryPath,
            );
          })(),
      };
    } finally {
      archive.close();
    }
  }

  /// 从源 EPUB 重新读取目录，供旧导入数据修复使用。
  /// 只重建目录树，不改章节 ID、正文与阅读位置。
  static List<TocNode> resolveLegacyToc(
    String sourcePath,
    List<Chapter> chapters,
  ) {
    final archive = EpubArchive.open(sourcePath);
    try {
      return resolveTocInArchive(archive, chapters);
    } finally {
      archive.close();
    }
  }

  /// EPUB归档、MOBI读取索引和旧出版物目录共用恢复，不重建章节或改正文。
  static List<TocNode> resolveTocInArchive(
    EpubArchive archive,
    List<Chapter> chapters,
  ) => resolveTocWithSource(archive, chapters).nodes;

  static ({List<TocNode> nodes, bool fromKindleIndent}) resolveTocWithSource(
    EpubArchive archive,
    List<Chapter> chapters,
  ) {
    final package = EpubPackage.parse(
      archive,
      EpubPackage.readOpfPath(archive),
    );
    var (raw, fromKindleIndent) = const EpubParser()._readRawToc(
      archive,
      package,
      {},
      restoreKindleIndent: true,
    );
    final recovery = TocTargetRecovery(raw);
    if (recovery.needed) {
      for (final item in package.spine) {
        recovery.record(item.entryPath, archive.readText(item.entryPath));
      }
      raw = recovery.recover(raw);
    }
    // 旧章节保存的是 OPF 相对 href，NCX 解析后则是归档内完整路径。
    final idsByHref = {
      for (final c in chapters)
        if (c.href != null) c.href!: c.id,
    };
    final hrefs = <String, String>{};
    for (final item in package.spine) {
      final id = idsByHref[item.href];
      if (id != null) hrefs[item.entryPath] = id;
    }
    final nodes = const EpubParser().buildToc(
      raw,
      hrefs,
      chapters,
      coverBoundaries: tocBookCoverBoundaries(
        archive,
        package,
        raw,
        hrefs,
        chapters,
      ),
    );
    return (nodes: nodes, fromKindleIndent: fromKindleIndent);
  }

  /// 容器宽松探测：mimetype 缺失、非首条目或被压缩时提示，但不拒绝导入。
  bool _mimetypeLooksValid(EpubArchive archive) {
    final entry = archive.find('mimetype');
    if (entry == null) return false;
    if (entry.isCompressed) return false;
    try {
      return archive.readText('mimetype').trim() == 'application/epub+zip';
    } catch (_) {
      return false;
    }
  }
}
