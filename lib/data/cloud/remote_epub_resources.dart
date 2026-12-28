part of 'remote_epub.dart';

extension _RemoteEpubResources on RemoteEpub {
  Future<ChapterContent> _withImages(
    ChapterContent content, {
    bool countOnly = false,
  }) async {
    if (countOnly) {
      // 页数估算只需排版尺寸，不需要画背景或写临时图片。
      for (final block in content.blocks) {
        for (final key in [
          block.resourcePath,
          ...block.inlineImages.map((i) => i.resourcePath),
        ]) {
          if (key == null || !key.startsWith('res/')) continue;
          final name = key.substring(4);
          if (sizes.containsKey(name) && !_imageSizes.containsKey(name)) {
            _imageSizes[name] = sniffImageSize(await zip.entry(name)).toIndex();
          }
        }
      }
    } else {
      await _prepareImages(
        chapterImageResources(content)
            .where((name) => name.startsWith('res/'))
            .map((name) => name.substring(4)),
      );
    }
    if (_imageSizes.isEmpty) return content;
    return fillPublicationImageDimensions(content, (name) => _imageSizes[name]);
  }

  Future<Map<String, ResolvedImage>> _prepareImages(
    Iterable<String> names,
  ) async {
    final images = <String, ResolvedImage>{};
    var total = 0;
    final ordered =
        names
            .where(
              (name) =>
                  sizes.containsKey(name) &&
                  publicationImageEntry(name, _media[name]),
            )
            .toSet()
            .toList()
          ..sort(
            (a, b) => zip.index
                .entry(a)
                .localHeaderOffset
                .compareTo(zip.index.entry(b).localHeaderOffset),
          );
    for (final name in ordered) {
      total += sizes[name]!;
      if (total > 256 * 1024 * 1024) throw const CloudError('章节资源过大，请下载后阅读');
    }
    // 小图在相同 Range 块内共用请求，在相隔较远时可以同时取回。
    // 大图单独准备，避免并行解压放大峰值内存。
    for (var at = 0; at < ordered.length;) {
      final first = at++;
      var bytes = sizes[ordered[first]]!;
      while (at < ordered.length &&
          at - first < 3 &&
          bytes + sizes[ordered[at]]! <= 2 * 1024 * 1024) {
        bytes += sizes[ordered[at++]]!;
      }
      if (at == first + 1) {
        images[ordered[first]] = await _picture(ordered[first]);
      } else {
        final batch = await Future.wait([
          for (var i = first; i < at; i++) _picture(ordered[i]),
        ]);
        for (var i = first; i < at; i++) {
          images[ordered[i]] = batch[i - first];
        }
      }
    }
    return images;
  }

  Future<ResolvedImage> _picture(String path) async {
    if (_pictures[path] case final cached?) return cached;
    final pending = _loadingPictures[path] ??= _saveImage(path);
    try {
      return _pictures[path] = await pending;
    } finally {
      if (identical(_loadingPictures[path], pending)) {
        _loadingPictures.remove(path);
      }
    }
  }

  Future<ResolvedImage> _saveImage(String path) async {
    final bytes = await zip.entry(path);
    final dim = sniffImageSize(bytes);
    final suffix = p.posix.extension(path).toLowerCase();
    final extension = RegExp(r'^\.[a-z0-9]{1,12}$').hasMatch(suffix)
        ? suffix
        : '';
    final key = '${cloudKey(path)}$extension';
    final file = File(p.join(folder.path, key));
    if (!await file.exists()) {
      final data = extension == '.svg' ? await _embedSvg(path, bytes) : bytes;
      await file.writeAsBytes(data);
    }
    // 摘要只作为磁盘文件名。正文、背景、封面及旧的在线图片键都能找到同一文件。
    _resources['res/$key'] = file.path;
    _resources['res/$path'] = file.path;
    return ResolvedImage.fromIndex(
      'res/$path',
      _imageSizes[path] = dim.toIndex(),
    );
  }

  Future<Uint8List> _embedSvg(String path, Uint8List bytes) async {
    final names = await _svgReferences(path, bytes);
    if (names.isEmpty) return bytes;
    final files = <String, Uint8List>{};
    var remaining = EpubArchive.maxEntryBytes;
    for (final name in names) {
      final size = sizes[name];
      if (size == null || size > remaining) continue;
      remaining -= size;
      files[name] = await zip.entry(name);
    }
    return _renderSvg(path, bytes, files);
  }

  // 与离线共用 SVG 的链接提取、位图格式核验和内嵌大小限制。
  static Future<Set<String>> _svgReferences(String path, Uint8List bytes) =>
      Isolate.run(() {
        final wanted = <String>{};
        preparePublicationSvg(path, bytes, (ref) {
          wanted.add(ref);
          return null;
        });
        return wanted;
      });

  static Future<Uint8List> _renderSvg(
    String path,
    Uint8List bytes,
    Map<String, Uint8List> files,
  ) => Isolate.run(
    () => preparePublicationSvg(path, bytes, (name) => files[name]),
  );

  Future<int> _probeDirection() async {
    var probe = OpeningDirectionProbe(_package.primaryVertical);
    var budget = openingProbeBytes;
    final sheets = <String, String>{};
    try {
      for (final (i, item) in _package.spine.take(openingProbeLimit).indexed) {
        if (item.isNav) continue;
        final path = item.entryPath;
        final length = sizes[path];
        if (!item.isXhtml || length == null || length > budget) break;
        budget -= length;
        final source = await document(i);
        if (source == null) break;
        final references = await RemoteEpub._references(source, path);
        final todo = references.styles;
        while (todo.isNotEmpty) {
          final name = todo.first;
          todo.remove(name);
          final size = sizes[name];
          if (size == null || size > budget || sheets.containsKey(name)) {
            continue;
          }
          budget -= size;
          final text = _styles[name] ??= decodeTextBytes(await zip.entry(name));
          sheets[name] = text;
          todo.addAll(importedStyleSheets(name, text));
        }
        final result = await _inspectOpening(probe, i, path, source, sheets);
        probe = result.$1;
        if (!result.$2) break;
      }
    } on CloudError catch (error) {
      if (error == changedFile) rethrow;
      // 方向是可选信息。后续章短时不可读，不影响当前已经准备好的扉页。
    } on FormatException {
      // 与本地一样沿用已确认的卷首页和 OPF 方向。
    }
    return probe.count;
  }

  static Future<(OpeningDirectionProbe, bool)> _inspectOpening(
    OpeningDirectionProbe probe,
    int index,
    String path,
    String source,
    Map<String, String> sheets,
  ) => Isolate.run(() {
    final page = openingPageBuilder(
      path,
      (name) => sheets[name],
    ).convert(source);
    return (probe, probe.needsNext(index, path, page));
  });
}
