import '../../../core/errors/import_error.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/services/toc_entry_index.dart';
import 'epub_archive.dart';
import 'xhtml_blocks.dart';

/// 分卷和卷内标题确定后，共用导入时的算法补齐缺少的章内位置。
void completeKindleTocPositions(
  EpubArchive archive,
  List<TocNode> toc,
  Map<String, String> chapterIdsByPath,
  ImageResolver resolveImage,
  Map<String, Map<String, double?>> positions,
  Map<String, Map<String, double>> headings, {
  bool Function()? isCancelled,
  bool includeSingle = false,
}) {
  final titlesByChapter = collectTocTitles(toc);
  final pending = <String, List<String>>{};
  void flush() {
    if (pending.isEmpty) return;
    if (isCancelled?.call() == true) {
      throw const ImportFailure(ImportErrorCode.cancelled);
    }
    final paths = pending.keys.toList(growable: false);
    XhtmlBlockBuilder.statisticsBatch(
      const [],
      paths,
      resolveImage,
      rawSources: archive.readBytesBatch(paths),
      legacyMobi: archive.legacyMobi,
      tocFragments: pending,
      tocPositions: positions,
      tocHeadings: headings,
    );
    pending.clear();
  }

  for (final MapEntry(key: path, value: chapterId)
      in chapterIdsByPath.entries) {
    final titles = titlesByChapter[chapterId];
    final fragments = {
      for (final title in titles ?? const <TocTitleRef>[]) title.anchorId ?? '',
    };
    if ((!includeSingle && (titles?.length ?? 0) < 2) ||
        fragments.every((fragment) => fragment.isEmpty)) {
      positions.remove(path);
      headings.remove(path);
      continue;
    }
    final previous = positions[path];
    if (previous != null &&
        headings.containsKey(path) &&
        fragments.every(previous.containsKey)) {
      positions[path] = {for (final key in fragments) key: previous[key]};
      continue;
    }
    positions.remove(path);
    headings.remove(path);
    pending[path] = fragments.toList(growable: false);
    if (pending.length == 4) flush();
  }
  flush();
}
