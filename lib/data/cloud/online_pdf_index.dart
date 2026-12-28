part of 'online_book.dart';

/// 只存页长、整页图和大纲落点。关闭时不留下逐页正文和渲染图片。
class _PdfIndex {
  final lengths = <int>[];
  final heights = <double>[];
  final positions = <String, Map<String, double?>>{};
  final pending = <int, Future<ChapterContent>>{};
  // 首屏通常也是扫描起点，保留最近一页未补背景插图的原始内容以免重复解析。
  ChapterContent? recent;
  Future<List<PdfOutlineNode>>? outline;
  Future<int>? handle;
  bool complete = false;
}

extension OnlinePdfIndex on OnlineBook {
  Map<String, Map<String, double?>>? get pdfPositions =>
      _pdfIndex.complete ? _pdfIndex.positions : null;

  Future<List<PdfOutlineNode>> _pdfOutline() =>
      _pdfIndex.outline ??= pdf!.document.loadOutline().catchError((Object e) {
        _pdfIndex.outline = null;
        throw e;
      });

  Future<ChapterContent> _pdfRaw(int index) {
    final recent = _pdfIndex.recent;
    if (recent != null && recent.pdfPage?.index == index) {
      return Future.value(recent);
    }
    return _pdfIndex.pending[index] ??= _readPdfPage(index).whenComplete(() {
      _pdfIndex.pending.remove(index);
    });
  }

  Future<ChapterContent> _readPdfPage(int index) async {
    // 原生调用在 PDFium 自己的队列，补读范围的回调可独立运行。每次只占用一页。
    final handle = await (_pdfIndex.handle ??= pdf!.document
        .useNativeDocumentHandle((address) => address));
    final page = await PdfrxEntryFunctions.instance.compute(
      readPdfPageContent,
      (handle, index),
    );
    if (_file?.failure == changedFile) throw changedFile;
    return _pdfIndex.recent = page;
  }

  Future<void> _scanPdf(bool Function() stopped) async {
    final state = _pdfIndex;
    final version = _file!.cacheKey;
    final key = version == null ? null : cloudKey('pdf-pages-1:$version');
    if (key != null && state.lengths.isEmpty) {
      final bytes = await _disk?.read(key, -5);
      if (stopped()) return;
      if (bytes != null && _restorePdf(bytes)) return;
    }
    final outline = await _pdfOutline();
    final targets = <int, List<PdfOutlineNode>>{};
    void collect(List<PdfOutlineNode> nodes) {
      for (final node in nodes) {
        final page = node.dest?.pageNumber;
        if (page != null) (targets[page - 1] ??= []).add(node);
        collect(node.children);
      }
    }

    collect(outline);
    while (!stopped() && state.lengths.length < count) {
      final i = state.lengths.length;
      final content = await (_bodies[(i, true)] ?? _pdfRaw(i));
      if (stopped()) return;
      final height = content.pdfPage!.height;
      for (final node in targets[i] ?? const <PdfOutlineNode>[]) {
        recordPdfTarget(state.positions, content, 1, pdfOutlineY(node, height));
      }
      if (content.pdfScanImage?.resourcePath case final path?) {
        scanPages[path] = i;
      }
      state.heights.add(height);
      state.lengths.add(content.textLength);
      _sessionContent._report((i + 1) / count);
      await Future<void>.delayed(Duration.zero);
    }
    if (stopped()) return;
    final nodes = pdfOutlineNodes(outline, chapters, state.heights);
    _installPdf(state.lengths, nodes);
    if (key != null) {
      _disk?.put(
        key,
        -5,
        utf8.encode(
          jsonEncode([
            state.lengths,
            scanPages,
            state.positions,
            nodes.map((n) => n.toJson()).toList(),
          ]),
        ),
      );
    }
  }

  bool _restorePdf(Uint8List bytes) {
    try {
      final raw = jsonDecode(utf8.decode(bytes)) as List;
      final lengths = List<int>.from(raw[0]);
      if (lengths.length != count || lengths.any((n) => n < 0)) return false;
      final scans = Map<String, int>.from(raw[1]);
      if (scans.values.any((i) => i < 0 || i >= count)) return false;
      final positions = (raw[2] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, Map<String, double?>.from(v)),
      );
      final nodes = [for (final n in raw[3]) TocNode.fromJson(n)];
      scanPages.addAll(scans);
      _pdfIndex.positions.addAll(positions);
      _installPdf(lengths, nodes);
      return true;
    } catch (_) {
      // 可重建的派生数据残缺，继续按页取原件。
      return false;
    }
  }

  void _installPdf(List<int> lengths, List<TocNode> nodes) {
    chapters = [for (var i = 0; i < count; i++) pdfPageChapter(i, lengths[i])];
    if (nodes.isNotEmpty) _navigation = nodes;
    _pdfIndex.complete = true;
    _pdfIndex.heights.clear();
  }
}
