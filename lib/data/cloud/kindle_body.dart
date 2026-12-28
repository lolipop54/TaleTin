part of 'remote_kindle.dart';

extension KindleBody on RemoteKindle {
  /// 首屏与相邻预读并发时，先确定的边界不可再移动。顺读直接用已有的
  /// 字节恢复容器和安全段首。冷跳没有前一窗口时仍兼容原有的字节落点。
  Future<Uint8List> _window(int i) async {
    final (part, start, end) = _segments[i];
    final base = _starts[i] - start;
    if (!_actualStarts.containsKey(i)) {
      _rememberStart(i, base + await _cut(part, start));
    }
    final lo = _actualStarts[i]! - base;
    final next = i + 1;
    if (next == _segments.length || _segments[next].$1 != part) {
      return _part(part, lo, end);
    }
    if (_actualStarts[next] case final hi?) return _part(part, lo, hi - base);
    final hi = await _cut(part, end);
    final bytes = await _part(part, lo, hi);
    if (!_actualStarts.containsKey(next) &&
        !_pictureParts.contains(part) &&
        native.encoding != 1252 &&
        (start == 0 || _boundaries.containsKey(i))) {
      try {
        final safe = await mobiPreviewBoundary(
          bytes,
          minimumBytes: end - lo - 4096,
          previous: _boundaries[i],
        );
        if (safe != null && !_actualStarts.containsKey(next)) {
          _boundaries[next] = safe;
          _rememberStart(next, base + lo + safe.bytes);
        }
      } on FormatException {
        // 缺失结束标签或旧书中混有无效字节时，保留原先的兼容窗口。
      }
    }
    _rememberStart(next, base + hi);
    return Uint8List.sublistView(bytes, 0, _actualStarts[next]! - base - lo);
  }

  static final _older = RegExp(r'^kindle-(\d+)$');
  static final _range = RegExp(r'^ks-(\d+)-(\d+)$');
  static final _target = RegExp(r'^pos-(\d+)$');
  static final _resource = RegExp(
    r'^resource(\d{5,6})\.(?:jpe?g|png|gif|bmp|webp|svg)$',
    caseSensitive: false,
  );
  static final _svg = RegExp(r'^flow(\d{5,6})\.svg$');
  static final _style = RegExp(r'\bflow\d+\.css\b', caseSensitive: false);

  String? revisedLinkChapter(String previousId, String fragment) {
    final index = _index;
    final old = int.tryParse(_older.firstMatch(previousId)?[1] ?? '');
    final at = int.tryParse(_target.firstMatch(fragment)?[1] ?? '');
    if (index == null || old == null || old >= oldCount || at == null) {
      return null;
    }
    // 旧窗口可能在名义边界前 4 KiB 内闭合，链接保留的是原书绝对字节。
    final (_, start, end) = _segments[old];
    if (at < _starts[old] - 4096 ||
        at >= _starts[old] + end - start ||
        at >= index.recipes.bases.last) {
      return null;
    }
    return index.chapters[index.segmentAt(at)].id;
  }

  String _indexedTarget(_KindleIndex index, String path, String fragment) {
    final position = int.tryParse(_target.firstMatch(fragment)?[1] ?? '');
    final i = position != null && position < index.recipes.bases.last
        ? index.segmentAt(position)
        : ordinal(path);
    if (i == null) return path;
    if (fragment.isNotEmpty) (index.fragments[i] ??= {}).add(fragment);
    return index.chapters[i].href!;
  }

  Future<String> _indexedSource(_KindleIndex index, int i) =>
      index.recipes.source(
        this,
        index.chapters[i].href!,
        (index.fragments[i] ?? const <String>{})
            .where(_target.hasMatch)
            .toSet(),
        links: true,
      );

  Future<ChapterContent> _indexedChapter(_KindleIndex index, int i) async {
    final entry = index.chapters[i];
    final path = entry.href!;
    final wanted = {...?index.fragments[i]};
    final markers = wanted.where(_target.hasMatch).toSet();
    final source = await index.recipes.source(this, path, markers);
    final images = <String, ResolvedImage>{};
    final styles = <String, String>{};
    // 各条资源名称是 libmobi 按记录号生成的。只准备当前 HTML 引用的资源。
    // 保持旧图片缓存键，跨扫描切换时同一幅图仍能用作位置锚点。
    Future<void> collectImages(Iterable<String> names) async {
      for (final key in names) {
        if (images.containsKey(key)) continue;
        final resource = _resource.firstMatch(key);
        final svg = _svg.firstMatch(key);
        if (resource == null && svg == null) continue;
        final uid = int.parse((resource ?? svg!)[1]!);
        final flow = svg == null ? null : index.recipes.flows[uid];
        if (svg != null
            ? flow == null
            : !index.recipes.resources.contains(uid)) {
          continue;
        }
        final number = flow == null ? uid + 1 : -uid;
        try {
          final image = await (_assets[number] ??= flow == null
              ? _image(number)
              : _flowImage(index.recipes, key, flow));
          images[key] = image;
          // CSS 背景仍保留原书资源名，正文图和旧书签沿用原有图片键。
          _paths['res/$key'] = _paths[image.resourcePath]!;
        } catch (_) {
          _assets.remove(number);
          rethrow;
        }
      }
    }

    final refs = await _references(source, path);
    final pending = refs.styles;
    final visited = <String>{};
    while (pending.isNotEmpty) {
      final key = pending.first;
      pending.remove(key);
      if (!visited.add(key)) continue;
      final text = await index.recipes.stylesheet(this, key);
      if (text == null) continue;
      styles[key] = text;
      pending.addAll(_style.allMatches(text).map((m) => m[0]!));
    }
    await collectImages(refs.images);
    final length = index.recipes.htmlBytes(path);
    final result = await preparedPublicationChapter(
      path: path,
      chapterId: entry.id,
      source: source,
      images: images,
      css: styles,
      fixedLayout: _source.fixedLayout,
      legacyMobi: native.version < 8,
      continuation: isKindleContinuation(path),
      markers: markers,
      fragments: wanted.difference(markers),
      ordinal: i,
      title: entry.title,
      titles: index.titles[entry.id] ?? const [],
      htmlBytes: length,
      sectionIdentity: needsPublicationSections(entry.textLength, length)
          ? cloudKey(
              'kindle:$kKindleSingleAnchorRevision:${_source.file.version}',
            )
          : null,
    );
    if (result.content.displaySourceJson?['backgroundResources']
        case final List backgrounds) {
      await collectImages(
        backgrounds
            .whereType<String>()
            .where((k) => k.startsWith('res/'))
            .map((k) => k.substring(4)),
      );
    }
    if (result.draft case final draft?) index.drafts[result.content] = draft;
    index.anchors.record(i, wanted, result.anchors);
    return result.content;
  }

  static Future<({Set<String> images, Set<String> styles})> _references(
    String source,
    String path,
  ) => Isolate.run(() => XhtmlBlockBuilder.dependencies(source, path));

  Future<ResolvedImage> _flowImage(
    _Recipes plan,
    String name,
    _Entry entry,
  ) async {
    final bytes = await plan.flow(this, entry);
    final dim = sniffImageSize(bytes);
    final wanted = <String>{};
    preparePublicationSvg(name, bytes, (path) {
      wanted.add(path);
      return null;
    });
    final images = <String, Uint8List>{};
    var budget = EpubArchive.maxEntryBytes;
    for (final key in wanted) {
      final match = _resource.firstMatch(key);
      if (match == null) continue;
      final uid = int.parse(match[1]!);
      if (!plan.resources.contains(uid)) continue;
      final record = native.firstResourceRecord + uid;
      final size = _source.offsets[record + 1] - _source.offsets[record];
      if (size > budget) continue;
      budget -= size;
      images[key] = await _source.record(record);
    }
    final file = File(p.join(folder.path, name));
    await file.writeAsBytes(
      preparePublicationSvg(name, bytes, (ref) => images[ref]),
    );
    _paths['res/$name'] = file.path;
    return ResolvedImage.fromIndex('res/$name', dim.toIndex());
  }

  Future<ChapterSections?> sections(
    Chapter chapter,
    Future<ChapterContent> Function() load,
  ) async {
    final index = _index;
    if (index == null ||
        !index.byId.containsKey(chapter.id) ||
        !needsPublicationSections(
          chapter.textLength,
          index.recipes.htmlBytes(chapter.href!),
        )) {
      return null;
    }
    final body = await load();
    final draft = index.drafts[body];
    if (draft == null) return null;
    final slicer = PublicationSectionSlicer(body, draft.cuts);
    return PublicationChapterSections(
      draft.plan.layoutIdentity,
      draft.plan,
      (i) async => slicer.read(i),
    );
  }

  // 扫描完成时阅读页、选区两端和听书可能同时核对同一章，合并并行请求。
  // 只保留尚在读取的结果，后续章节缓存由上层会话统一维护。
  Future<ChapterContent> _resolveBody(_KindleIndex? index, int i) {
    final key = (index != null, i);
    return _resolving.putIfAbsent(key, () {
      final task = index == null ? _preview(i) : _indexedChapter(index, i);
      return task.whenComplete(() {
        _resolving.remove(key);
      });
    });
  }

  /// 旧位置与已扫描位置双向转换。先用来源字节限制搜索范围，再用段内
  /// 上下文核对。不能把旧序号直接套到离线章节表，也不能按百分比搬移。
  Future<Locator?> resolveLocator(
    Locator location, {
    Future<ChapterContent> Function(int)? load,
  }) async {
    final index = _index;
    Future<ChapterContent> body(int i) =>
        load == null ? _resolveBody(index, i) : load(i);
    final old = _older.firstMatch(location.chapterId);
    final current = _range.firstMatch(location.chapterId);
    if (index == null && old != null) {
      final i = int.parse(old[1]!);
      if (i >= _segments.length) return null;
      final (part, start, _) = _segments[i];
      final continued = i + 1 < oldCount && _segments[i + 1].$1 == part;
      if (isPicturePage(i) ||
          (start == 0 && !continued) ||
          (location.exact.isEmpty &&
              location.prefix.isEmpty &&
              location.imageResource == null)) {
        return location;
      }
      // 顺读时的安全切点和冷跳时的旧切点可能差一段。先只核对要显示的正文，
      // 目标块与上下文仍相符就直接返回，不预读前后窗口。
      final shown = await body(i);
      if (_index != index) return resolveLocator(location, load: load);
      final block = shown.blocks
          .where((b) => b.id == location.blockId)
          .firstOrNull;
      if (block != null) {
        final here = LocatorMapper(
          bookId: location.bookId,
          contentVersion: location.contentVersion,
          chapterId: shown.chapterId,
        ).at(block, location.utf16Offset);
        if (here.utf16Offset == location.utf16Offset &&
            here.exact.startsWith(location.exact) &&
            here.prefix.endsWith(location.prefix) &&
            here.suffix.startsWith(location.suffix) &&
            here.imageResource == location.imageResource) {
          return location;
        }
      }
      final matcher = SourcePositionMatcher([location])
        ..add(shown.chapterId, shown.blocks);
      final same = matcher.finish().values.single;
      if (same != null) return _matched(location, same);
      if (matcher.hasAmbiguous) return null;
      for (final n in [if (start > 0) i - 1, if (continued) i + 1]) {
        final nearby = await body(n);
        if (_index != index) return resolveLocator(location, load: load);
        matcher.add(nearby.chapterId, nearby.blocks);
      }
      return _matched(location, matcher.finish().values.single);
    }
    if (index != null && current != null) {
      return index.byId.containsKey(location.chapterId) ? location : null;
    }
    final int first, last;
    if (index != null && old != null) {
      final i = int.parse(old[1]!);
      if (i >= _segments.length) return null;
      final (_, start, end) = _segments[i];
      final base = _starts[i] - start;
      // 旧客户端最多后退 4 KiB。重开没有原来的切点也覆盖这段，避免补读
      // 旧窗口只为找一个并不一定与上次相同的边界。
      final begin = _actualStarts[i] ?? base + math.max(0, start - 4096);
      first = index.segmentAt(begin);
      last = index.segmentAt(base + end - 1);
    } else if (index == null && current != null) {
      final start = int.parse(current[1]!), end = int.parse(current[2]!);
      if (end <= start || start >= _flows.first.$2) return null;
      first = _segmentAt(start);
      final atEnd = _segmentAt(math.min(_flows.first.$2 - 1, end - 1));
      final next = atEnd + 1;
      last =
          next < oldCount &&
              _segments[next].$1 == _segments[first].$1 &&
              _starts[next] - end < 4096
          ? next
          : atEnd;
    } else {
      return null;
    }
    var probe = location;
    if (location.exact.isEmpty &&
        location.prefix.isEmpty &&
        location.imageResource == null) {
      if (old == null || location.utf16Offset != 0) return null;
      final i = int.parse(old[1]!);
      final original = await _resolveBody(null, i);
      final opening = original.blocks.firstOrNull;
      if (opening == null ||
          (location.blockId.isNotEmpty && opening.id != location.blockId)) {
        return null;
      }
      // 旧书架可能只记了章号，先在真实的旧首块生成摘录。原范围的起点
      // 可能在新节中段，不能把它直接换成新节第一个块。
      probe = LocatorMapper(
        bookId: location.bookId,
        contentVersion: location.contentVersion,
        chapterId: original.chapterId,
      ).at(opening, 0);
    }
    final matcher = SourcePositionMatcher([probe]);
    for (var i = first; i <= last; i++) {
      final content = await body(i);
      if (_index != index) return resolveLocator(location, load: load);
      matcher.add(content.chapterId, content.blocks);
    }
    return _matched(location, matcher.finish().values.single);
  }

  // 同名短标题、重复插图等无法唯一识别时，留给上层保留原有位置。
  Locator? _matched(Locator location, Locator? exact) => exact == null
      ? null
      : location.copyWith(
          chapterId: exact.chapterId,
          blockId: exact.blockId,
          utf16Offset: exact.utf16Offset,
          exact: exact.exact,
          prefix: exact.prefix,
          suffix: exact.suffix,
          imageSide: exact.imageSide,
          imageResource: exact.imageResource,
        );
}
