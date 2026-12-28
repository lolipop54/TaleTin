part of 'remote_kindle.dart';

/// 目录、各节字数和切分表一次提交。入口章节保留原书字节范围，旧书架和
/// 无磁盘缓存的新会话都可先找到范围，不必为恢复阅读从书头开始读。
class _KindleIndex {
  _KindleIndex(Uint8List packed, Map meta)
    : recipes = _Recipes(packed),
      title = meta['title'] as String?,
      author = meta['author'] as String? {
    final translation = <String, String>{};
    final rows = meta['chapters'] as List;
    for (final row in rows) {
      final path = row['href'] as String;
      final offset = recipes.absolute(path);
      if (starts.isNotEmpty && starts.last >= offset) throw invalidKindle;
      starts.add(offset);
    }
    if (starts.isEmpty || starts.last >= recipes.bases.last) {
      throw invalidKindle;
    }
    for (final (i, row) in rows.indexed) {
      final path = row['href'] as String;
      final end = i + 1 < starts.length ? starts[i + 1] : recipes.bases.last;
      final id = 'ks-${starts[i]}-$end';
      byPath[path] = i;
      byId[id] = i;
      translation[row['id'] as String] = id;
      chapters.add(
        Chapter(
          id: id,
          ordinal: i,
          title: row['title'] as String,
          textLength: row['textLength'] as int,
          href: path,
          contentPath: 'content/1/$id.json',
        ),
      );
    }
    TocNode convert(TocNode node) {
      final id = node.chapterId == null ? null : translation[node.chapterId]!;
      if (id != null && node.fragment != null) {
        (fragments[byId[id]!] ??= {}).add(node.fragment!);
      }
      return TocNode(
        title: node.title,
        chapterId: id,
        fragment: node.fragment,
        children: node.children.map(convert).toList(),
      );
    }

    for (final e in meta['toc'] as List) {
      toc.add(convert(TocNode.fromJson(e)));
    }
    for (final e in (meta['positions'] as Map? ?? {}).entries) {
      final id = translation[e.key];
      if (id != null) {
        positions[id] = (e.value as Map).map(
          (k, v) => MapEntry(k as String, (v as num?)?.toDouble()),
        );
      }
    }
  }

  final _Recipes recipes;
  final String? title, author;
  final chapters = <Chapter>[];
  final toc = <TocNode>[];
  late final titles = collectTocTitles(toc);
  final drafts = Expando<PublicationDraft>();
  final starts = <int>[];
  final byPath = <String, int>{};
  final byId = <String, int>{};
  final fragments = <int, Set<String>>{};
  final positions = <String, Map<String, double?>>{};
  final anchors = PublicationAnchorIndex();

  int segmentAt(int offset) {
    var lo = 0, hi = starts.length;
    while (lo + 1 < hi) {
      final mid = (lo + hi) ~/ 2;
      if (starts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static Future<_KindleIndex> cached(Uint8List data) => Isolate.run(() {
    final length = ByteData.sublistView(data).getUint32(0);
    return _KindleIndex(
      Uint8List.sublistView(data, 4, 4 + length),
      jsonDecode(utf8.decode(Uint8List.sublistView(data, 4 + length))) as Map,
    );
  });

  static Future<_KindleIndex?> download(
    String directory,
    String file,
    int length,
    String type,
  ) => Isolate.run(() async {
    if (!p.equals(bookSourcePath(directory, type), file)) return null;
    final root = p.join(directory, 'content', '$kContentVersion');
    final doc = jsonDecode(
      File(p.join(root, 'manifest.json')).readAsStringSync(),
    );
    final stat = File(file).statSync();
    final source = doc['sourceIndex'];
    final mobi = source?['mobiIndex'];
    if (source is! Map ||
        mobi is! Map ||
        source['format'] != type ||
        source['sourceBytes'] != length ||
        stat.size != length ||
        source['sourceStamp'] != sourceFingerprint(stat) ||
        doc['tocRevision'] != kKindleSingleAnchorRevision ||
        mobi['pageBreakSplits'] != 1 ||
        mobi['navigationTitles'] != 1) {
      return null;
    }
    final index = File(p.join(root, 'mobi.index'));
    if (index.lengthSync() != mobi['bytes'] ||
        index.lengthSync() > EpubArchive.maxEntryBytes ||
        await sourceFileDigest(index.path) != mobi['sha256']) {
      return null;
    }
    return _KindleIndex(index.readAsBytesSync(), {
      'chapters': doc['chapters'],
      'toc': doc['toc'],
      'positions': source['tocPositions1'],
      'title': doc['title'],
      'author': doc['author'],
    });
  });
}

extension KindleIndexing on RemoteKindle {
  bool get needsScan =>
      indexedChapters == null && !_source.fixedLayout && _pictureParts.isEmpty;
  List<Chapter>? get indexedChapters => _index?.chapters ?? _compatible;
  List<TocNode>? get indexedToc =>
      _index?.toc ?? (_compatible == null ? null : _directory ?? const []);
  String? get author => _index?.author;
  String? get bookTitle => _index?.title;

  String? _indexKey(RangeFile file) => file.cacheKey == null
      ? null
      : cloudKey('kindle-1:$kKindleSingleAnchorRevision:${file.cacheKey}');

  Future<void> restoreIndex(
    RangeFile file, {
    ({String directory, String file})? download,
  }) async {
    final key = _indexKey(file);
    if (key == null || !needsScan) return;
    final data = await file.disk?.read(key, -4);
    if (data != null) {
      try {
        if (ByteData.sublistView(data).getUint32(0) == 0) {
          final values =
              jsonDecode(utf8.decode(Uint8List.sublistView(data, 4))) as List;
          if (values.length != _segments.length) throw invalidKindle;
          await navigation();
          _compatible = _measuredChapters(values.cast<int>());
          return;
        }
        _install(await _KindleIndex.cached(data));
        return;
      } catch (_) {
        // 损坏、截断或旧格式的缓存不替代真实记录，仍可用下载索引恢复。
      }
    }
    if (download == null) return;
    try {
      final index = await _KindleIndex.download(
        download.directory,
        download.file,
        file.length,
        file.entry.ext.substring(1),
      );
      if (index != null) _install(index);
    } catch (_) {
      // 下载源正在更新或被移除时，在线路径自行重建。
    }
  }

  void _install(_KindleIndex index) {
    if (_closed) return;
    final plan = index.recipes;
    if (plan.recordCount != _source.count ||
        plan.parts.length != _parts.length ||
        plan.firstText != native.firstTextRecord ||
        plan.offsets.length != native.textRecordCount + 1) {
      throw invalidKindle;
    }
    if (_source.variableRecords) {
      // HUFF 的每条解压长度可以不同。复用离线扫描记录的完整边界。
      _offsets.setAll(0, plan.offsets);
      _head = _tail = plan.offsets.length - 1;
    }
    _index = index;
    _toc = Future.value(index.toc);
  }

  Future<void> scan(
    RangeFile file,
    bool Function() stopped,
    void Function(double) progress,
  ) async {
    if (!needsScan || stopped() || _closed) return;
    final key = _indexKey(file);
    if (native.encoding == 1252) {
      return _measureCompatible(file, stopped, progress, key);
    }
    final root = await folder.createTemp('scan_');
    final messages = ReceivePort();
    SendPort? cancel;
    (_KindleIndex, Uint8List?)? output;
    try {
      final local = File(p.join(root.path, 'index${file.entry.ext}'));
      await _stage(local, stopped, progress);
      if (_closed || stopped()) return;
      messages.listen((event) {
        if (event is SendPort) {
          cancel = event;
        } else if (_closed || stopped()) {
          cancel?.send(true);
        } else if (event is double) {
          progress(.4 + .59 * event);
        }
      });
      output = await _scanKindle(
        local.path,
        file.entry.name,
        messages.sendPort,
        key != null && file.disk != null,
      );
    } on MobiReadFailure catch (error) {
      if (error.status != 6) rethrow;
    } finally {
      messages.close();
      // 只删除本任务 createTemp 生成的子目录。用户退出时外层也会回收会话目录。
      if (await root.exists()) await root.delete(recursive: true);
    }
    if (_closed || stopped()) return;
    if (output == null) {
      return _measureCompatible(
        file,
        stopped,
        (v) => progress(.4 + .6 * v),
        key,
      );
    }
    final (result, encoded) = output;
    // 此后不得再等待磁盘任务。正文和上层的章节表在同一次交接中切换。
    _install(result);
    if (key != null && encoded != null) file.disk?.put(key, -4, encoded);
  }

  // 与离线 direct 一样，CP1252 和词典不支持 GTMOBI02。只在原生明确报告
  // 不支持时走兼容解码，逐节复用正文转换计数，不能拿字节数冒充实测结果。
  Future<void> _measureCompatible(
    RangeFile file,
    bool Function() stopped,
    void Function(double) progress,
    String? key,
  ) async {
    await navigation();
    final lengths = <int>[];
    for (var i = 0; i < _segments.length; i++) {
      if (stopped() || _closed) return;
      lengths.add((await _preview(i, measuring: true)).textLength);
      progress(.99 * lengths.length / _segments.length);
    }
    if (stopped() || _closed) return;
    _compatible = _measuredChapters(lengths);
    if (key != null) {
      final packed = BytesBuilder(copy: false)
        ..add(Uint8List(4))
        ..add(utf8.encode(jsonEncode(lengths)));
      file.disk?.put(key, -4, packed.takeBytes());
    }
  }

  List<Chapter> _measuredChapters(List<int> lengths) => [
    for (final (i, length) in lengths.indexed)
      Chapter(
        id: chapterId(i),
        ordinal: i,
        href: href(i),
        title: title(i),
        contentPath: 'content/1/remote-$i.json',
        textLength: length,
      ),
  ];

  /// 本地 libmobi 同步读取记录。首屏提交后，顺序转交选中版本的压缩正文、
  /// 必需结构记录和图片格式头；不展开 HTML，也不把临时输入放进永久缓存。
  /// 每次只保留一小段压缩数据，HTTP 请求继续走当前版本的低优先级范围队列。
  Future<void> _stage(
    File target,
    bool Function() stopped,
    void Function(double) progress,
  ) async {
    final file = _source.file, offsets = _source.offsets;
    final first = native.firstTextRecord;
    final after = first + native.textRecordCount;
    final resources = native.firstResourceRecord;
    final table = await file.read(
      0,
      math.min(offsets.first, 80 + _source.count * 8),
    );
    final view = ByteData.sublistView(table);
    final out = await target.open(mode: FileMode.write);
    try {
      await out.writeFrom(table);
      var written = table.length;
      var i = 0;
      while (i < _source.count) {
        if (_closed || stopped()) return;
        final start = offsets[i];
        var next = i + 1;
        if (i >= first && i < after) {
          while (next < after && offsets[next + 1] - start <= 1024 * 1024) {
            next++;
          }
        }
        final length = offsets[next] - start;
        if (length > 50 * 1024 * 1024) throw invalidKindle;
        final Uint8List bytes;
        // 双版本原件不再读取早期 KF7 正文。首记录及 BOUNDARY 保留原值。
        if (i > 0 && i < first - 2 && i < resources) {
          final stop = math.min(first - 2, resources);
          await out.writeFrom(Uint8List(stop - i));
          while (i < stop) {
            view.setUint32(78 + i * 8, written++);
            i++;
          }
          continue;
        } else if ((i < first - 2 || i >= after) &&
            i >= resources &&
            length > 128 &&
            i != 0) {
          final header = await file.read(start, 128);
          bytes = sniffBitmapMime(header) != null
              ? header
              : await file.read(start, length);
        } else {
          bytes = await file.read(start, length);
        }
        for (; i < next; i++) {
          view.setUint32(78 + i * 8, written + offsets[i] - start);
        }
        await out.writeFrom(bytes);
        written += bytes.length;
        progress(.4 * offsets[i] / file.length);
      }
      await out.setPosition(0);
      await out.writeFrom(table);
    } finally {
      await out.close();
    }
  }
}

/// 与离线导入共用原生链接重写、分段、目录补救、逐节正文权重和锚点。
/// 只把结果与原生读取索引交回会话，缓存中不含正文和资源数据。
Future<(_KindleIndex, Uint8List?)> _scanKindle(
  String path,
  String name,
  SendPort updates,
  bool cache,
) => Isolate.run(() async {
  var cancelled = false;
  final stop = ReceivePort()..listen((_) => cancelled = true);
  updates.send(stop.sendPort);
  MobiPublicationSource? source;
  try {
    source = await MobiPublicationSource.build(
      path,
      isCancelled: () => cancelled,
      onProgress: (value) => updates.send(value * .55),
    );
    final recipe = source.exportIndex();
    final doc = await const EpubParser().parse(
      ParseRequest(
        format: path.toLowerCase().endsWith('.mobi')
            ? BookFormat.mobi
            : BookFormat.azw3,
        sourcePath: path,
        displayName: name,
        workDir: p.dirname(path),
        contentVersion: kContentVersion,
        indexedContent: true,
      ),
      entryArchive: EpubArchive.entries(source),
      prepareReadingSections: false,
      onProgress: (value) => updates.send(.55 + .45 * (value ?? 0)),
      isCancelled: () => cancelled,
    );
    final meta = {
      'title': doc.title,
      'author': doc.author,
      'chapters': [
        for (final c in doc.chapters)
          {
            'id': c.id,
            'title': c.title,
            'href': c.href,
            'textLength': c.textLength,
          },
      ],
      'toc': [for (final n in doc.toc) n.toJson()],
      'positions': doc.sourceIndex?.tocPositions,
    };
    final index = _KindleIndex(recipe, meta);
    if (!cache) return (index, null);
    final packed = BytesBuilder(copy: false)
      ..add((ByteData(4)..setUint32(0, recipe.length)).buffer.asUint8List())
      ..add(recipe)
      ..add(utf8.encode(jsonEncode(meta)));
    return (index, packed.takeBytes());
  } finally {
    source?.close();
    stop.close();
  }
});
