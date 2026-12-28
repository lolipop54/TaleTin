part of 'remote_kindle.dart';

/// 目录只需 INDX 和相关标题记录。等读者打开正文后再请求，不为解析 NCX 重建全书。
extension KindleNavigation on RemoteKindle {
  Future<List<TocNode>> navigation() => _toc ??= _loadNavigation();

  Future<List<TocNode>> _loadNavigation() async {
    if (_closed || _segments.isEmpty || _pictureParts.isNotEmpty) {
      return const [];
    }
    try {
      final index = await _Directory(_source.file)
          .open(folder, navigation: true);
      final String? xml;
      try {
        xml = index.readNavigationRanges();
      } finally {
        index.close();
      }
      if (xml == null || _closed) return const [];
      final nodes = await _navigationPoints(xml);
      if (_index case final index?) return index.toc;
      final result = <TocNode>[];
      TocNode? convert(RawTocEntry point) {
        final children = point.children
            .map(convert)
            .whereType<TocNode>()
            .toList();
        final target = point.href ?? '';
        final at = switch (target.split('/')) {
          ['pos', final value] => int.tryParse(value),
          ['fid', final number, final delta] => _offset(number, delta),
          _ => null,
        };
        if (at == null || at < 0 || at >= _flows.first.$2) {
          return children.isEmpty
              ? null
              : TocNode(title: point.title, children: children);
        }
        final ordinal = _segmentAt(at);
        _anchors.putIfAbsent(ordinal, () => {}).add(at);
        _titles.putIfAbsent(ordinal, () => point.title);
        return TocNode(
          title: point.title,
          chapterId: 'kindle-$ordinal',
          fragment: 'pos-$at',
          children: children,
        );
      }

      for (final item in nodes) {
        final point = convert(item);
        if (point != null) result.add(point);
      }
      CloudOpeningTrace.mark('kindle-toc', result.length);
      return _directory = result;
    } on MobiReadFailure {
      return const [];
    } on FormatException {
      return const [];
    } on CloudError catch (e) {
      if (e == changedFile) rethrow;
      _toc = null;
      return const [];
    }
  }

  // 正文按标签边界切开，实际起点可能比名义的 32 KiB 边界早几字节。
  // 只在读到该段时校正目录与链接。目录首次加载不能为找边界读取全书。
  void _rememberStart(int i, int start) {
    if (_actualStarts.containsKey(i)) return;
    _actualStarts[i] = start;
    if (_index != null || start == _starts[i]) return;
    final previous = _anchors[i - 1];
    if (previous == null) return;
    final moved = previous.where((at) => at >= start).toSet();
    if (moved.isEmpty) return;
    previous.removeAll(moved);
    (_anchors[i] ??= {}).addAll(moved);
    final nodes = _directory;
    if (nodes == null) return;
    final keys = {for (final at in moved) 'pos-$at'};
    TocNode relocate(TocNode node) => TocNode(
      title: node.title,
      fragment: node.fragment,
      chapterId: keys.contains(node.fragment) ? 'kindle-$i' : node.chapterId,
      children: node.children.map(relocate).toList(),
    );
    final adjusted = nodes.map(relocate).toList();
    _directory = adjusted;
    _toc = Future.value(adjusted);
    onDirectoryAdjusted?.call(adjusted);
  }

  Future<Map<String, BodyAnchor>> pointsFor(int i) {
    final index = _index;
    if (index != null) {
      return index.anchors.forChapter(
        i,
        index.fragments[i] ?? const <String>{},
        (i) => _indexedChapter(index, i),
      );
    }
    return _positions.forChapter(
      i,
      (_anchors[i] ?? const <int>{}).map((at) => 'pos-$at'),
      _preview,
    );
  }

  Map<String, Map<String, double?>> get anchorPositions =>
      _index?.positions ?? _positions.fractions((i) => 'kindle-$i');

  int? _offset(String number, String delta) {
    final fid = int.tryParse(number), offset = int.tryParse(delta);
    return fid == null || fid < 0 || fid >= _fragments.length || offset == null
        ? null
        : _fragments[fid] + offset;
  }
}

// 沿用整本导入的标题清洗、空节点过滤和分卷规则。
Future<List<RawTocEntry>> _navigationPoints(String xml) =>
    Isolate.run(() => parseNcxDocument(xml, 'toc.ncx'));
