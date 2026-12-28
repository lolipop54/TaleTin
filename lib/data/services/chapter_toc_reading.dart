part of '../repositories/file_chapter_content_repository.dart';

extension _ChapterTocReading on FileChapterContentRepository {
  Future<Map<String, BodyAnchor>?> _readAnchors(
    String bookId,
    Chapter chapter,
    Set<String> fragments,
  ) async {
    if (chapter.href == null || !await _indexed(bookId, chapter)) return null;
    return (await _contentWorker()).bodyAnchors(bookId, chapter, fragments);
  }

  Future<Map<String, List<TxtTocSection>>> _cachedTxtSections(
    String bookId,
    List<Chapter> chapters,
  ) async {
    if (chapters.isEmpty) return const {};
    final directory = p.dirname(chapterAbsolutePath(bookId, chapters.first));
    final key = '$bookId/$directory';
    final cached = _txtSections.remove(key);
    late final Future<Map<String, List<TxtTocSection>>> reading;
    reading =
        cached ??
        _loadTxtTocSections(bookId, directory, chapters).catchError((
          Object error,
          StackTrace stack,
        ) {
          if (identical(_txtSections[key], reading)) _txtSections.remove(key);
          Error.throwWithStackTrace(error, stack);
        });
    _txtSections[key] = reading;
    while (_txtSections.length > 2) {
      _txtSections.remove(_txtSections.keys.first);
    }
    return reading;
  }

  Future<Map<String, List<TxtTocSection>>> _loadTxtTocSections(
    String bookId,
    String directory,
    List<Chapter> chapters,
  ) async {
    final index = (await _manifest(directory))?.sourceIndex;
    if (index?.format == 'txt') {
      return (await _contentWorker()).txtTocSections(
        bookId,
        directory,
        index!,
        chapters,
      );
    }
    return {
      for (final chapter in chapters)
        chapter.id: TxtChapterSections.tocOf(
          await _readChapterFile(bookId, chapter, textOnly: true),
        ),
    };
  }

  Future<List<TocNode>> _readToc(String bookId, int contentVersion) async {
    final key = '$bookId/$contentVersion';
    if (_tocKey == key && _toc != null) return _toc!;
    final file = File(
      p.join(
        libraryRoot,
        bookId,
        'content',
        '$contentVersion',
        'manifest.json',
      ),
    );
    var nodes = const <TocNode>[];
    var chapters = const <Chapter>[];
    var encoding = '';
    Map<String, dynamic>? manifest;
    TocLocations? locations;
    if (await file.exists()) {
      try {
        final snapshot = await _manifest(p.dirname(file.path));
        final decoded = snapshot?.data;
        if (decoded != null) {
          manifest = decoded;
          if (snapshot!.sourceIndex case final index?) {
            locations = (
              anchors: index.tocPositions,
              headings: index.tocHeadings,
            );
          }
          encoding = decoded['encoding'] as String? ?? '';
          final rawToc = decoded['toc'];
          if (rawToc is List) {
            nodes = [
              for (final raw in rawToc)
                if (raw is Map) TocNode.fromJson(raw.cast<String, Object?>()),
            ];
          }
          final rawChapters = decoded['chapters'];
          if (rawChapters is List) {
            chapters = [
              for (final raw in rawChapters)
                if (raw is Map)
                  Chapter(
                    id: raw['id'] as String? ?? '',
                    ordinal: (raw['ordinal'] as num?)?.toInt() ?? 0,
                    title: raw['title'] as String? ?? '',
                    contentPath: raw['path'] as String? ?? '',
                    textLength: (raw['textLength'] as num?)?.toInt() ?? 0,
                    href: raw['href'] as String?,
                  ),
            ];
          }
        }
      } on FormatException {
        // 目录读不出来不阻断阅读：界面降级为章节平铺
        nodes = const [];
      }
    }
    final directory = p.join(libraryRoot, bookId);
    final rawIndex = manifest?['sourceIndex'];
    final legacySource = rawIndex == null && chapters.isNotEmpty
        ? legacyKindleSourcePath(directory)
        : null;
    final legacyFormat = legacySource == null
        ? null
        : p.extension(legacySource).toLowerCase().substring(1);
    // 新导入已生成完整目录。旧书按目录版本和源文件格式判断需要补哪些资料。
    if (chapters.isNotEmpty &&
        manifest != null &&
        needsTocRecovery(manifest, legacyFormat: legacyFormat)) {
      final epub = chapters.any((chapter) => chapter.href != null);
      final index = rawIndex is Map
          ? SourceContentIndex.fromJson(rawIndex.cast<String, dynamic>())
          : null;
      final source = File(
        legacySource ??
            bookSourcePath(directory, index?.format ?? (epub ? 'epub' : 'txt')),
      );
      final kindle = epub && isKindleTocFormat(index?.format ?? legacyFormat);
      if (await source.exists()) {
        try {
          var updatedNodes = nodes;
          TocLocations? updatedLocations;
          if (epub) {
            final recovered = await recoverPublicationToc(
              sourcePath: source.path,
              bookDirectory: directory,
              contentDirectory: file.parent.path,
              chapters: chapters,
              existing: nodes,
              previousRevision: (manifest['tocRevision'] as num?)?.toInt() ?? 0,
              index: index,
            );
            if (recovered == null) return nodes;
            if (recovered.nodes.isNotEmpty) updatedNodes = recovered.nodes;
            updatedLocations = recovered.locations;
          } else {
            updatedNodes = await recoverTxtToc(
              bookDirectory: directory,
              chapters: chapters,
              nodes: nodes,
              encoding: encoding,
              preparation: textPreparation,
            );
          }
          // 目录和完成标记在同一次替换中保存，原有正文、块号和阅读位置继续使用。
          final next = File('${file.path}.next');
          await next.writeAsString(
            jsonEncode({
              ...manifest,
              'toc': updatedNodes.map((node) => node.toJson()).toList(),
              'tocRevision': kindle ? kKindleTocRecoveryRevision : kTocRevision,
              if (updatedLocations != null && rawIndex is Map)
                'sourceIndex': {
                  ...rawIndex,
                  'tocPositions1': updatedLocations.anchors,
                  'tocHeadings1': updatedLocations.headings,
                },
            }),
            flush: true,
          );
          await next.rename(file.path);
          final changed = !identical(updatedNodes, nodes);
          nodes = updatedNodes;
          locations = updatedLocations ?? locations;
          _manifests.remove(p.dirname(file.path));
          if (kindle && (changed || updatedLocations != null)) {
            await (await _contentWorker()).invalidate(bookId);
          }
        } on Object {
          // 原文件或修复保存失败时仍可用旧目录，下次读取可以继续尝试。
          if (kindle) return nodes;
        }
      } else if (kindle) {
        return nodes;
      }
    }
    _tocKey = key;
    _toc = nodes;
    _tocLocations = locations;
    return nodes;
  }
}
