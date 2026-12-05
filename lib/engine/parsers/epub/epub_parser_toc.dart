part of 'epub_parser.dart';

extension _EpubParserToc on EpubParser {
  /// 读取目录：优先 EPUB3 nav，其次 NCX；同时收集 href→标题。
  (List<RawTocEntry>, bool) _readRawToc(
    EpubArchive archive,
    EpubPackage package,
    Map<String, String> titles, {
    Map<String, String>? navigationDocuments,
    bool restoreKindleIndent = false,
  }) {
    List<RawTocEntry> entries = const [];
    final navItem = package.navItem;
    if (navItem != null && archive.contains(navItem.entryPath)) {
      final source = archive.readText(navItem.entryPath);
      // 有些书把 nav 目录页也列入正文；归档条目只读一次，正文复用后释放。
      if (package.spine.any((item) => item.entryPath == navItem.entryPath)) {
        navigationDocuments?[navItem.entryPath] = source;
      }
      entries = availableTocEntries(
        parseNavDocument(source, navItem.entryPath),
        archive.contains,
      );
    }
    if (entries.isEmpty) {
      final ncxItem = package.ncxItem;
      if (ncxItem != null && archive.contains(ncxItem.entryPath)) {
        entries = availableTocEntries(
          parseNcxDocument(
            archive.readText(ncxItem.entryPath),
            ncxItem.entryPath,
          ),
          archive.contains,
        );
      }
    }
    final mobi = mobiHtmlToc(archive, package);
    if (mobi != null) {
      final available = availableTocEntries(mobi, archive.contains);
      if (available.isNotEmpty) entries = available;
    }
    // 读章使用原有标题来源，目录升级不改变章节元数据和旧备份口径。
    _collectTitles(entries, titles);
    final indented = restoreKindleIndent
        ? kindleIndentToc(
            archive,
            package,
            entries,
            navigationDocuments: navigationDocuments,
          )
        : null;
    return (indented ?? entries, indented != null);
  }

  void _collectTitles(List<RawTocEntry> entries, Map<String, String> titles) {
    for (final entry in entries) {
      final href = entry.href;
      if (href != null) titles.putIfAbsent(href, () => entry.title);
      _collectTitles(entry.children, titles);
    }
  }

  /// 保留书内明确给出的目录层级；读取文件数较多不能证明目录只列了卷名。
  List<TocNode> _buildToc(
    List<RawTocEntry> raw,
    Map<String, String> spineHrefs,
    List<Chapter> chapters, {
    Map<String, int> coverBoundaries = const {},
  }) {
    final covers = <TocNode, int>{};
    List<TocNode> mapEntries(List<RawTocEntry> entries) {
      final nodes = <TocNode>[];
      for (final entry in entries) {
        final chapterId = entry.href == null ? null : spineHrefs[entry.href];
        final children = mapEntries(entry.children);
        if (chapterId == null &&
            children.isEmpty &&
            !coverBoundaries.containsKey(entry.href)) {
          continue;
        }
        final node = TocNode(
          title: entry.title,
          chapterId: chapterId,
          fragment: entry.fragment,
          children: children,
        );
        nodes.add(node);
        if (coverBoundaries[entry.href] case final boundary?) {
          covers[node] = boundary;
        }
      }
      return nodes;
    }

    final nodes = mapEntries(raw);
    if (nodes.isEmpty) {
      return [
        for (final c in chapters) TocNode(title: c.title, chapterId: c.id),
      ];
    }

    return groupTocBookCovers(nodes, chapters, covers);
  }
}
