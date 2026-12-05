import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../domain/models/book_document.dart';
import '../../domain/models/source_content_index.dart';
import '../../domain/repositories/chapter_content_repository.dart';
import '../../engine/parsers/epub/epub_archive.dart';
import '../../engine/parsers/epub/epub_package.dart';
import '../../engine/parsers/epub/epub_parser.dart';
import '../../engine/parsers/epub/kindle_toc_positions.dart';
import '../../engine/parsers/epub/xhtml_blocks.dart';
import '../../engine/parsers/mobi/mobi_html_toc.dart';
import '../../engine/parsers/mobi/mobi_toc_title_repair.dart';
import 'indexed_chapter_reader.dart';
import 'indexed_publication.dart';

/// 只从已核验的同一原书恢复目录，不重导入、改章节ID或写阅读位置。
Future<({List<TocNode> nodes, TocLocations? locations})?>
recoverPublicationToc({
  required String sourcePath,
  required String bookDirectory,
  required String contentDirectory,
  required List<Chapter> chapters,
  required List<TocNode> existing,
  required int previousRevision,
  SourceContentIndex? index,
}) => Isolate.run(() async {
  final kindle = isKindleTocFormat(
    index?.format ??
        p.extension(sourcePath).toLowerCase().replaceFirst('.', ''),
  );
  if (!kindle && previousRevision >= 5) {
    return (nodes: existing, locations: null);
  }
  EpubArchive archive;
  if (index != null) {
    final reader = IndexedChapterReader.open(
      bookDirectory,
      contentDirectory,
      preparedIndex: (kContentVersion, index),
    );
    try {
      await reader.verifySource();
      archive = openIndexedPublication(sourcePath, contentDirectory, index);
    } finally {
      await reader.close();
    }
  } else if (Directory('$contentDirectory/publication').existsSync()) {
    archive = EpubArchive.directory(
      '$contentDirectory/publication',
      mobiSource: kindle ? sourcePath : null,
    );
  } else {
    archive = EpubArchive.open(sourcePath);
  }
  try {
    final (:nodes, :fromKindleIndent) = EpubParser.resolveTocWithSource(
      archive,
      chapters,
    );
    final sourceNodes = nodes;
    if (!kindle) return (nodes: sourceNodes, locations: null);
    final titleRepair =
        previousRevision < kKindleTocTitleRevision ||
            index?.mobiIndex['navigationTitles'] != 1
        ? MobiTocTitleRepair.read(sourcePath, archive)
        : null;
    final package = EpubPackage.parse(
      archive,
      EpubPackage.readOpfPath(archive),
    );
    final canonical = restoreMobiTocVolumes(
      archive,
      package,
      titleRepair?.apply(sourceNodes, chapters) ?? sourceNodes,
      chapters,
    );
    final saved = previousRevision < 5 || existing.isEmpty
        ? canonical
        : restoreMobiTocVolumes(
            archive,
            package,
            previousRevision < kKindleTocTitleRevision
                ? titleRepair?.apply(existing, chapters) ?? existing
                : existing,
            chapters,
          );
    final knownIds = {for (final chapter in chapters) chapter.id};
    final savedTargets = _tocTargets(saved);
    final sourceTargets = _tocTargets(canonical);
    // 第 8 版也可能保存过不完整的目录。按目标覆盖核对，有效目录保留原层级和顺序。
    final updated =
        !fromKindleIndent &&
            savedTargets.keys.every((target) => knownIds.contains(target.$1)) &&
            sourceTargets.entries.every(
              (entry) => (savedTargets[entry.key] ?? 0) >= entry.value,
            )
        ? saved
        : canonical;
    if (updated.isEmpty && existing.isNotEmpty) return null;
    if (index == null) return (nodes: updated, locations: null);

    final chapterByHref = {for (final c in chapters) c.href: c.id};
    final idsByPath = {
      for (final item in package.spine)
        item.entryPath: ?chapterByHref[item.href],
    };
    final anchors = {
      for (final MapEntry(key: path, value: id) in idsByPath.entries)
        path: ?index.tocPositions[id],
    };
    final headings = {
      for (final MapEntry(key: path, value: id) in idsByPath.entries)
        path: ?index.tocHeadings[id],
    };
    completeKindleTocPositions(
      archive,
      updated,
      idsByPath,
      (path) => index.images.containsKey(path)
          ? ResolvedImage(resourcePath: 'res/$path', width: -1, height: -1)
          : null,
      anchors,
      headings,
    );
    return (
      nodes: updated,
      locations: (
        anchors: {
          for (final MapEntry(key: path, value: id) in idsByPath.entries)
            id: ?anchors[path],
        },
        headings: {
          for (final MapEntry(key: path, value: id) in idsByPath.entries)
            id: ?headings[path],
        },
      ),
    );
  } finally {
    archive.close();
  }
});

Map<(String, String), int> _tocTargets(List<TocNode> toc) {
  final targets = <(String, String), int>{};
  void visit(TocNode node) {
    if (node.chapterId case final id?) {
      targets.update(
        (id, node.fragment ?? ''),
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    node.children.forEach(visit);
  }

  toc.forEach(visit);
  return targets;
}
