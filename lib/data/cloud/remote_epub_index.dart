part of 'remote_epub.dart';

/// 保存标题、正文长度、目录树与待授权插图清单，正文仍按需读取。
class RemoteEpubIndex {
  RemoteEpubIndex(
    this.chapters,
    this.toc, {
    List<String> remotePictures = const [],
    this.tocPositions = const {},
    this.tocHeadings = const {},
  }) : _pictures = RemotePictureCatalog.prepare(remotePictures);
  final List<Chapter> chapters;
  final List<TocNode> toc;
  final Map<String, Uri> _pictures;
  List<String> get remotePictures => [
    for (final uri in _pictures.values) uri.toString(),
  ];
  final Map<String, Map<String, double?>> tocPositions;
  final Map<String, Map<String, double>> tocHeadings;

  static Map<String, Map<String, T>> _fractions<T extends double?>(
    Object? raw,
  ) => (raw as Map? ?? {}).map(
    (chapter, entries) => MapEntry(
      chapter as String,
      (entries as Map).map((name, number) {
        final fraction = (number as num?)?.toDouble();
        if (fraction != null && !(fraction >= 0 && fraction <= 1)) {
          throw const FormatException('目录位置无效');
        }
        return MapEntry(name as String, fraction as T);
      }),
    ),
  );

  static Chapter _chapter(String path, int i, String title, int length) =>
      Chapter(
        id: path,
        ordinal: i,
        title: title,
        href: path,
        contentPath: 'content/1/remote-$i.json',
        textLength: length,
      );

  Uint8List encode() => utf8.encode(
    jsonEncode([
      [
        for (final c in chapters) [c.id, c.title, c.textLength],
      ],
      [for (final n in toc) n.toJson()],
      remotePictures,
      tocPositions,
      tocHeadings,
    ]),
  );

  static Future<RemoteEpubIndex?> read(Uint8List data, List<String> spine) =>
      Isolate.run(() {
        final raw = jsonDecode(utf8.decode(data));
        if (raw is! List || raw.length != 5 || raw[0].length != spine.length) {
          return null;
        }
        final chapters = <Chapter>[];
        for (final (i, path) in spine.indexed) {
          final row = raw[0][i];
          if (row[0] != path || row[2] < 0) return null;
          chapters.add(_chapter(path, i, row[1], row[2]));
        }
        return RemoteEpubIndex(
          chapters,
          [for (final value in raw[1]) TocNode.fromJson(value)],
          remotePictures: (raw[2] as List).cast<String>(),
          tocPositions: _fractions<double?>(raw[3]),
          tocHeadings: _fractions<double>(raw[4]),
        );
      });

  // 仅使用下载记录已核对过版本的本地清单，不能按同名或相同大小借用另一本书。
  // 阅读器的在线章节 ID 是归档路径，不能直接拿本地 chxxxx 去跳转。
  static Future<RemoteEpubIndex?> fromDownload(
    String directory,
    String file,
    int length,
    List<String> spine,
  ) => Isolate.run(() {
    if (!p.equals(bookSourcePath(directory, 'epub'), file)) return null;
    final stat = File(file).statSync();
    if (stat.size != length) return null;
    final path = p.join(
      directory,
      'content',
      '$kContentVersion',
      'manifest.json',
    );
    final raw = jsonDecode(File(path).readAsStringSync()) as Map;
    final source = raw['sourceIndex'];
    final rows = raw['chapters'];
    if (raw['tocRevision'] != kTocRevision ||
        source is! Map ||
        source['format'] != 'epub' ||
        source['sourceBytes'] != length ||
        source['sourceStamp'] != sourceFingerprint(stat) ||
        rows is! List ||
        rows.length != spine.length) {
      return null;
    }
    final translate = <String, String>{};
    final chapters = <Chapter>[];
    for (final (i, name) in spine.indexed) {
      final row = rows[i];
      final id = row['id'] as String;
      final entries = source['chapters'][id];
      if (entries is! List || entries.length != 1 || entries.first != name) {
        return null;
      }
      translate[id] = name;
      chapters.add(_chapter(name, i, row['title'], row['textLength']));
    }
    TocNode remap(TocNode n) => TocNode(
      title: n.title,
      chapterId: n.chapterId == null ? null : translate[n.chapterId]!,
      fragment: n.fragment,
      children: n.children.map(remap).toList(),
    );
    return RemoteEpubIndex(
      chapters,
      [for (final n in raw['toc']) remap(TocNode.fromJson(n))],
      remotePictures: (source['remotePictures'] as List? ?? const [])
          .cast<String>(),
      tocPositions: _fractions<double?>(source['tocPositions1']),
      tocHeadings: _fractions<double>(source['tocHeadings1']),
    );
  });
}

typedef _Batch = Map<String, PackedPublicationEntry>;

extension RemoteEpubScan on RemoteEpub {
  bool get needsScan =>
      !fixedLayout &&
      fullIndex == null &&
      _package.spine.any((item) => item.isXhtml);

  String? _indexKey(RangeFile file) => file.cacheKey == null
      ? null
      : cloudKey('epub-toc-2:$kTocRevision:${file.cacheKey}');

  Future<void> restoreIndex(
    RangeFile file, {
    ({String directory, String file})? download,
  }) async {
    final key = _indexKey(file);
    if (key == null || !needsScan) return;
    final data = await file.disk?.read(key, -3);
    if (data != null) {
      try {
        final result = await RemoteEpubIndex.read(data, spine);
        if (result != null) _install(result);
      } catch (_) {
        // 缓存损坏时还可以从同版下载记录恢复。
      }
    }
    if (fullIndex == null && download != null) {
      try {
        final result = await RemoteEpubIndex.fromDownload(
          download.directory,
          download.file,
          file.length,
          spine,
        );
        if (result != null) _install(result);
      } catch (_) {
        // 下载版可能已移除或正在重解析，按正常在线流程生成索引。
      }
    }
  }

  void _install(RemoteEpubIndex result) {
    final byPath = {for (final (i, path) in spine.indexed) path: i};
    void visit(TocNode node) {
      if (byPath[node.chapterId] case final i?) register(i, node.fragment);
      node.children.forEach(visit);
    }

    result.toc.forEach(visit);
    _titles = collectTocTitles(result.toc);
    pictureCatalog.merge(result._pictures);
    fullIndex = result;
    _navigation = null;
    _rawNavigation = null;
  }

  Future<void> scan(
    RangeFile file,
    bool Function() stopped, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (!needsScan || stopped()) return;
    final raw = await _rawToc();
    if (stopped()) return;
    final key = _indexKey(file);
    final paths = {
      for (final item in _package.spine)
        if (item.isXhtml) item.entryPath,
    };
    if (raw.every((node) => node.children.isEmpty)) {
      final targets = raw.map((node) => node.href).toSet();
      for (final item in _package.navigationSpine) {
        if (targets.contains(item.entryPath) &&
            item.isXhtml &&
            sizes.containsKey(item.entryPath)) {
          paths.add(item.entryPath);
        }
      }
    }
    // 按压缩包位置合并相邻请求。目录和进度始终按 OPF 阅读顺序重建。
    int offset(String path) => zip.index.entry(path).localHeaderOffset;
    final ordered = paths.toList()
      ..sort((a, b) => offset(a).compareTo(offset(b)));
    final total = ordered.fold<int>(0, (sum, name) => sum + sizes[name]!);
    var done = 0;
    final requests = ReceivePort();
    final worker = _scanEntries(
      requests.sendPort,
      _package,
      raw,
      sizes,
      key != null && file.disk != null,
    );
    worker.whenComplete(requests.close).ignore();
    var at = 0;
    await for (final reply in requests.cast<SendPort>()) {
      if (stopped() || at == ordered.length) {
        reply.send(null);
        break;
      }
      try {
        // 下次请求表示上一批的统计已完成。最后一步要等目录恢复及安装成功。
        if (done > 0 && done < total) onProgress?.call(done, total);
        final first = at;
        var size = 0;
        while (at < ordered.length && at - first < 16 && size < 512 * 1024) {
          size += sizes[ordered[at++]]!;
        }
        final batch = <String, PackedPublicationEntry>{};
        for (var i = first; i < at; i++) {
          if (stopped()) break;
          final path = ordered[i];
          final start = offset(path);
          if (!file.available(start, 1)) {
            // 向后合并至多 512 KiB，遇到插图等大间隔就停下来。
            var end = start;
            for (var j = i; j < ordered.length; j++) {
              final h = zip.index.entry(ordered[j]);
              if (h.localHeaderOffset - end > file.chunk ||
                  h.localHeaderOffset - start >= 512 * 1024) {
                break;
              }
              end =
                  h.localHeaderOffset +
                  h.compressedSize +
                  30 +
                  ordered[j].length;
            }
            await file.readAt(
              start,
              math.min(file.length - start, math.min(512 * 1024, end - start)),
              priority: ReadPriority.indexing,
            );
          }
          if (!stopped()) batch[path] = await zip.packed(path);
        }
        reply.send(stopped() ? null : batch);
        if (stopped()) break;
        done += size;
      } catch (_) {
        reply.send(null);
        await worker;
        rethrow;
      }
    }
    final (result, encoded) = await worker;
    if (stopped() || result == null) return;
    _install(result);
    onProgress?.call(total, total);
    if (key != null && encoded != null) file.disk?.put(key, -3, encoded);
  }
}

// 每次只交接一批压缩内容。一个后台线程持有目录冲突记录和统计，
// 避免每处理一章复制整份资源表，也不向阅读线程回传 HTML 或正文块。
Future<(RemoteEpubIndex?, Uint8List?)> _scanEntries(
  SendPort requests,
  EpubPackage package,
  List<RawTocEntry> raw,
  Map<String, int> sizes,
  bool persist,
) => Isolate.run(() async {
  const parser = EpubParser();
  final titles = <String, String>{};
  parser.collectTitles(raw, titles);
  final recovery = TocTargetRecovery(raw);
  final fragments = publicationTocFragments(raw);
  final positions = <String, Map<String, double?>>{};
  final headings = <String, Map<String, double>>{};
  final covers = <String>{};
  final remotePictures = <String>{};
  final lengths = <String, int>{};
  final media = {
    for (final item in package.manifest.values) item.entryPath: item.mediaType,
  };
  ResolvedImage? image(String path) {
    final type = media[path];
    if (!sizes.containsKey(path) || !publicationImageEntry(path, type)) {
      return null;
    }
    return ResolvedImage(resourcePath: 'res/$path', width: -1, height: -1);
  }

  while (true) {
    final reply = ReceivePort();
    requests.send(reply.sendPort);
    final batch = await reply.first as _Batch?;
    if (batch == null) break;
    final names = batch.keys.toList();
    final bytes = [for (final entry in batch.values) entry.decode()];
    if (recovery.needed) {
      for (final (i, path) in names.indexed) {
        recovery.record(path, decodeTextBytes(bytes[i]));
        for (final id in recovery.possibleFragments(path)) {
          (fragments[path] ??= []).add(id);
        }
      }
    }
    final stats = XhtmlBlockBuilder.statisticsBatch(
      const [],
      names,
      image,
      rawSources: bytes,
      remoteCatalog: remotePictures,
      tocFragments: fragments,
      tocPositions: positions,
      tocHeadings: headings,
    );
    for (final (i, path) in names.indexed) {
      final info = stats[i];
      if (info.singleImagePath != null) covers.add(path);
      titles[path] = EpubParser.chapterTitle(
        titles[path],
        info,
        package.coverItem?.entryPath,
      );
      lengths[path] = info.textLength;
    }
  }
  final ids = <String, String>{};
  final chapters = <Chapter>[];
  for (final item in package.spine) {
    final path = item.entryPath;
    // 图片页只占一个位置，统计不能把位图当成 XHTML 解压送入正文转换器。
    final length = item.isXhtml ? lengths[path] : 1;
    if (length == null) return (null, null);
    ids[path] = path;
    chapters.add(
      RemoteEpubIndex._chapter(
        path,
        chapters.length,
        titles[path] ?? '',
        length,
      ),
    );
  }
  final entries = recovery.recover(raw);
  final toc = parser.buildToc(
    entries,
    ids,
    chapters,
    coverBoundaries: publicationCoverBoundaries(
      package,
      entries,
      ids,
      chapters,
      covers.contains,
    ),
  );
  if (recovery.needed) {
    final titles = collectTocTitles(toc);
    for (final path in recovery.conflicts) {
      final used = {
        for (final item in titles[path] ?? const <TocTitleRef>[])
          item.anchorId ?? '',
      };
      if (used.every((id) => id.isEmpty)) {
        positions.remove(path);
        headings.remove(path);
      } else {
        positions[path]?.removeWhere((key, _) => !used.contains(key));
      }
    }
  }
  final result = RemoteEpubIndex(
    chapters,
    toc,
    remotePictures: remotePictures.toList(),
    tocPositions: positions,
    tocHeadings: headings,
  );
  return (result, persist ? result.encode() : null);
});
