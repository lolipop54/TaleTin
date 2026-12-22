part of 'chapter_layout.dart';

class _LazyMeasuredBlocks implements MeasuredBlockSource {
  _LazyMeasuredBlocks(
    this.chapter,
    this.content,
    this.options,
    BlockMeasurementCache? cache, {
    required this.cacheEnabled,
    this.countOnly = false,
    MeasuredParagraphs? paragraphs,
    required DisplayTree displayTree,
    this.rowBase = 0,
    int startBlock = 0,
    int? endBlock,
    this.includeChapterTitle = true,
  }) : measurementCache = cache,
       _cursor = startBlock,
       _endBlock = endBlock ?? content.blocks.length,
       measurer = BlockMeasurer(
         options,
         styleTable: ChapterStyler.layoutTableOf(content),
         displayTree: displayTree,
         cache: cache,
         paragraphs: paragraphs,
       ) {
    _tables = {for (final t in content.tables) t.blockIds.first: t};
    _tableIds = {
      ...content.tables.expand((t) => t.blockIds),
      ...displayTree.captionBlockIds,
    };
    _parallel = ParallelFlowLayout(
      content,
      measurer.displayTree!,
      ChapterStyler.layoutTableOf(content),
      options,
    );
    _contentTitle =
        includeChapterTitle &&
        options.insertChapterTitle &&
        ChapterLayout.firstBlockIsChapterTitle(content, chapter.title);
  }
  final Chapter chapter;
  final ChapterContent content;
  final LayoutOptions options;
  final BlockMeasurer measurer;
  final BlockMeasurementCache? measurementCache;
  final bool cacheEnabled, countOnly;
  int _base = 0, _scanned = 0, _lastFlow = 0;

  /// 段距可能回看跨过的空盒、定位图和叠放块，一直看到上一块正常正文。
  /// 表格和标题预读的后文仍在列表中；每次合并释放一批，避免反复搬动列表。
  void releaseBefore(int index) {
    for (; _scanned < index; _scanned++) {
      final block = values[_scanned - _base];
      if (!block.collapsesThrough &&
          !block.isPageImage &&
          !block.positionedOverlay) {
        _lastFlow = _scanned;
      }
    }
    if (_lastFlow - _base >= 32) {
      values.removeRange(0, _lastFlow - _base);
      _base = _lastFlow;
    }
  }

  final bool includeChapterTitle;
  final int rowBase;
  final values = <MeasuredBlock>[];
  final consumedBefore = <int>[0];
  final measuredById = <String, MeasuredBlock>{};
  final orders = <String, int>{};
  final _encoded = <Map<String, Object?>?>[];
  final _checkpointCursors = <int?>[];
  int encodedThrough = 0;
  bool deferCheckpointEncoding = false;
  int measureUs = 0, encodeUs = 0;
  late final _byId = {for (final b in content.blocks) b.id: b};
  late final Map<String, ContentTable> _tables;
  late final Set<String> _tableIds;
  late final ParallelFlowLayout _parallel;
  late final bool _contentTitle;
  int _cursor;
  final int _endBlock;
  // 随本段的迭代器保存。跨页背景可能延迟交付，必须等这一页真正取出。
  int? lastPageIndex;
  bool _started = false;
  bool _exhausted = false;
  int _requested = -1;
  bool _needsFormula = false;
  Future<void>? get waitingForMath =>
      _needsFormula ? measurer.mathNeededAt(_endBlock) : null;

  /// 同步分页器开始放一块之前，确认这一步所依赖的后文也已经可读。
  /// 空盒、背景图和连续标题不计入正文。只有整组判断才需要预读。
  bool canStartBlock(int index) {
    if (measurer.pendingFormulaBlock == null) return true;
    if (has(index)) {
      final block = this[index];
      if (!block.positionedOverlay && block.tableId == null) {
        if (block.kind != BlockKind.heading &&
            block.kind != BlockKind.image &&
            block.imageSize == null &&
            measurer.displayTree?.portraits[block.blockId] == null) {
          return true;
        }
        // 标题后可能接图和图注，人物题名后可能接肖像和生平。
        var needed = 2;
        for (var j = index + 1; has(j); j++) {
          final next = this[j];
          if (next.positionedOverlay || next.tableId != null) break;
          if (next.isPageImage ||
              next.collapsesThrough ||
              next.kind == BlockKind.heading) {
            continue;
          }
          if (--needed == 0) return true;
        }
      }
    }
    _needsFormula = true;
    return false;
  }

  int get cursor => _cursor;
  bool get needsCachedRows => values.length - _requested <= 3;

  /// 已写进断点的最后一块对应的正文游标。
  ///
  /// 不能直接用 [cursor]：最后量到的那一块还在等下一块决定盒子的下内边距，
  /// 没有交付、也没有写进断点；断点里若记了它，恢复时就会跳过这一块。
  int get checkpointRowCount =>
      _checkpointCursors.lastIndexWhere((cursor) => cursor != null) + 1;

  int checkpointCursorAt(int row) => _checkpointCursors[row]!;

  List<Map<String, Object?>> checkpointRows(int limit) =>
      List.generate(limit, (i) => _encoded[i]!, growable: false);

  bool encodeCheckpointRows(int limit, Stopwatch batch) {
    while (encodedThrough < limit && batch.elapsedMicroseconds < 1500) {
      _encodeNextCheckpointRow();
    }
    return encodedThrough >= limit;
  }

  void _encodeNextCheckpointRow() {
    final watch = readerWorkTraceEnabled ? (Stopwatch()..start()) : null;
    final i = encodedThrough++;
    _encoded[i] ??= {
      ...MeasuredBlockCodec.encode(values[i]),
      'sourceCursor': _checkpointCursors[i],
    };
    if (watch != null) encodeUs += watch.elapsedMicroseconds;
  }

  /// 已经量好、但还不知道「是不是盒子最后一块」的块。
  ///
  /// 盒子的下内边距要看下一块的 boxId 才能决定，所以这里最多缓存一块：
  /// 量到下一块时再把前一块交付出去，保证交付序列与 `ChapterLayout.produce`
  /// 的「整章量完再统一调整」得到完全相同的几何。
  final _pending = <_PendingBlock>[];

  /// 最后一个已交付的块，用来判断当前块是不是盒子的第一块。
  MeasuredBlock? _delivered;

  void _queue(MeasuredBlock block, {required int? sourceCursor}) {
    _pending.add(_PendingBlock(block, sourceCursor));
    _release();
  }

  void _addMeasured(MeasuredBlock block) {
    if (countOnly) {
      values.add(block);
      return;
    }
    if (!block.isDecoration || block.isTitleDecoration) {
      measuredById.putIfAbsent(block.blockId, () => block);
      orders.putIfAbsent(block.blockId, () => values.length);
    }
    consumedBefore.add(
      consumedBefore.last +
          (block.isDecoration && !block.isTitleDecoration && !block.isPageImage
              ? 0
              : block.text.length - block.displayPrefixLength + 1),
    );
    values.add(block);
  }

  /// 把能定下来的块交付出去：有下一块，或者正文已经量完。
  void _release() {
    while (_pending.length >= 2 || (_pending.isNotEmpty && _exhausted)) {
      final current = _pending.removeAt(0);
      final next = _pending.isEmpty ? null : _pending.first.block;
      final adjusted = current.block.fitBoxPart(_delivered, next);
      _delivered = adjusted;
      _addMeasured(adjusted);
      if (cacheEnabled) {
        _checkpointCursors.add(current.sourceCursor);
        _encoded.add(null);
        // 远跳先交付页，数值缓存等阅读画面稳定后分批编码。
        if (!deferCheckpointEncoding && encodedThrough == _encoded.length - 1) {
          _encodeNextCheckpointRow();
        }
      }
    }
  }

  // 后台只提前处理马上会被分页器读取的长表。下一步 has() 可能为段后
  // 留白或标题同页向前看几个块，所以在它进入同步测量前分批交出控制权。
  final _readyTables = <String, List<MeasuredBlock>>{};
  Iterable<PageSlice?> countSteps(Iterator<PageSlice?> pages) sync* {
    final tree = measurer.displayTree!;
    final large =
        _tables.entries
            .where(
              (e) =>
                  e.value.cells.length >= 32 &&
                  tree.blockIndexById.containsKey(e.key) &&
                  !_parallel.groups.containsKey(tree.blockIndexById[e.key]),
            )
            .toList()
          ..sort(
            (a, b) => tree.blockIndexById[a.key]!.compareTo(
              tree.blockIndexById[b.key]!,
            ),
          );
    var i = 0;
    while (true) {
      while (i < large.length) {
        final entry = large[i];
        final position = tree.blockIndexById[entry.key]!;
        if (position > _cursor + 4) break;
        i++;
        if (position < _cursor) continue;
        for (final batch in measureTableSteps(
          entry.value,
          _byId,
          options,
          cache: measurementCache,
          styleTable: ChapterStyler.layoutTableOf(content),
          displayTree: tree,
          order: content.blocks,
        )) {
          if (batch == null) {
            yield null;
          } else {
            _readyTables[entry.key] = batch;
          }
        }
      }
      if (!pages.moveNext()) break;
      yield pages.current;
    }
  }

  // 分页器可能向前读四块来决定标题同页、段间留白等。只对即将读取的
  // 普通长段分次测量。整段完成后仍按原顺序入队，表格和浮动组独立处理。
  final _readyParagraphs = <int, MeasuredBlock>{};
  int _checkedThrough = -1;

  Future<void>? prepareLongParagraph(
    NeighborPause pause,
    LayoutToken? token,
    void Function(LayoutToken?) check,
  ) {
    if (_checkedThrough < _cursor - 1) _checkedThrough = _cursor - 1;
    while (_checkedThrough < _cursor + 4 && _checkedThrough + 1 < _endBlock) {
      if (measurer.mathNeededAt(_checkedThrough + 1) != null) break;
      final i = ++_checkedThrough;
      final block = content.blocks[i];
      // 浮动组结束位置要到实际排版才知道，不抢先把组内正文当独立段落量。
      if (_parallel.groups.containsKey(i)) {
        _checkedThrough = i - 1;
        break;
      }
      if (_tableIds.contains(block.id) ||
          measurer.displayTree!.hiddenBlocks.contains(i) ||
          blockTextOf(block).length < 768) {
        continue;
      }
      return _measureLongParagraph(i, pause, () => check(token));
    }
    return null;
  }

  Future<void> _measureLongParagraph(
    int i,
    NeighborPause pause,
    void Function() check,
  ) async {
    final block = content.blocks[i];
    final watch = Stopwatch()..start();
    var batches = 0;
    Future<void> giveWay() async {
      if ((++batches).isEven) {
        await pause(inParagraph: true);
      } else {
        await Future<void>.delayed(Duration.zero);
      }
      check();
      watch.reset();
    }

    try {
      final result = measurer.measureSteps(
        block,
        withIndent: options.readerIndents(block.kind),
        asChapterTitle: _contentTitle && i == 0,
        breaks: (due: () => watch.elapsedMicroseconds >= 1350, pause: giveWay),
      );
      final measured = result is MeasuredBlock ? result : await result;
      check();
      _readyParagraphs[i] = measured;
    } catch (_) {
      // 取消这次预取后，同一任务仍可能被翻页请求接手，必须重新量这一段。
      _checkedThrough = i - 1;
      rethrow;
    }
  }

  /// 量下一块（表格按整块量）。返回是否还有内容可量。
  bool _measureNext() {
    if (!readerWorkTraceEnabled) return _measureNextBlock();
    final watch = Stopwatch()..start();
    final startEncodeUs = encodeUs;
    try {
      return _measureNextBlock();
    } finally {
      measureUs += watch.elapsedMicroseconds - (encodeUs - startEncodeUs);
    }
  }

  bool _measureNextBlock() {
    if (_cursor >= _endBlock) {
      if (!_exhausted) {
        for (final empty in measurer.measureBefore(content.blocks.length)) {
          _queue(empty, sourceCursor: _cursor);
        }
      }
      _exhausted = true;
      _release();
      return false;
    }
    final ordinal = _cursor++;
    final block = content.blocks[ordinal];
    for (final empty in measurer.measureBefore(ordinal)) {
      _queue(empty, sourceCursor: null);
    }
    final table = _tables[block.id];
    if (table == null &&
        measurer.displayTree?.hiddenBlocks.contains(ordinal) == true) {
      // 目录与旧书签仍可以引用此块，显示时不为它占位置。
    } else if (_parallel.groups.containsKey(ordinal)) {
      final group = _parallel.measure(ordinal, measurer);
      _cursor = _parallel.ends[ordinal]! + 1;
      for (var i = 0; i < group.length; i++) {
        _queue(group[i], sourceCursor: i == group.length - 1 ? _cursor : null);
      }
    } else if (table != null) {
      final group =
          _readyTables.remove(block.id) ??
          measureTable(
            table,
            _byId,
            options,
            cache: measurementCache,
            // 增量分页也要按同一份样式表量单元格，否则粗体、颜色和上下标会丢。
            styleTable: ChapterStyler.layoutTableOf(content),
            displayTree: measurer.displayTree,
            order: content.blocks,
          );
      for (var i = 0; i < group.length; i++) {
        // 表格整组按首格的游标续排：只有整组最后一块记游标，恢复时才不会从中间重开表格。
        _queue(group[i], sourceCursor: i == group.length - 1 ? _cursor : null);
      }
    } else if (!_tableIds.contains(block.id)) {
      _queue(
        _readyParagraphs.remove(ordinal) ??
            measurer.measure(
              block,
              withIndent: options.readerIndents(block.kind),
              asChapterTitle: _contentTitle && ordinal == 0,
            ),
        sourceCursor: _cursor,
      );
    }
    if (_cursor >= _endBlock) {
      for (final empty in measurer.measureBefore(_endBlock)) {
        _queue(empty, sourceCursor: _cursor);
      }
      _exhausted = true;
    }
    _release();
    return true;
  }

  bool restore(Map<String, dynamic> checkpoint) {
    final cursor = checkpoint['cursor'] as int;
    if (cursor < _cursor ||
        cursor > content.blocks.length ||
        (checkpoint['_from'] as int? ?? 0) != rowBase + values.length) {
      return false;
    }
    final raw = (checkpoint['blocks'] as List)
        .map((x) => Map<String, dynamic>.from(x as Map))
        .toList();
    final restored = raw.map(MeasuredBlockCodec.decode).toList();
    final allowed = {
      BlockMeasurer.titleBlockId,
      ...content.blocks.take(cursor).map((b) => b.id),
    };
    // 表格按整体测量：游标刚越过首格时，后面格子的测量也已经完成。
    for (final table in content.tables) {
      if (!allowed.contains(table.blockIds.first)) continue;
      allowed.addAll(table.blockIds);
      final tree = measurer.displayTree!;
      if (tree.captionBlockIds.isNotEmpty) {
        final index = tree.blockIndexById[table.blockIds.first]!;
        final root = tree.source!
            .chainOfBlock(index)
            .where((e) => e.role == 'table')
            .firstOrNull;
        if (root != null) {
          for (final node in tree.nodes[root.id].children.where(
            (n) => n.element.role == 'caption',
          )) {
            allowed.addAll(tree.blocksOf(node));
            allowed.add('__caption_${node.element.id}');
          }
        }
      }
      for (final cell in table.cells.where((c) => c.blocks.isEmpty)) {
        allowed.add(
          '__empty_${table.blockIds.first}_${cell.row}_${cell.column}',
        );
      }
    }
    final tree = measurer.displayTree!;
    for (final entry in tree.emptyGrids.entries) {
      if (tree.nodes[entry.key].element.anchor > cursor) continue;
      allowed.add(tree.anchorBlockId(tree.nodes[entry.key].element.anchor));
      for (final node in tree.nodes[entry.key].children.where(
        (n) => n.element.role == 'caption',
      )) {
        allowed.addAll(tree.blocksOf(node));
        allowed.add('__caption_${node.element.id}');
      }
    }
    // 无正文的显示装饰没有可以借用的正文块号，恢复时仍要能在显示树中找到装饰。
    final hasDecorationOnlyChapter =
        cursor == 0 && content.blocks.isEmpty && tree.emptyBefore(0).isNotEmpty;
    if (restored.any(
      (block) =>
          !allowed.contains(block.blockId) &&
          !(hasDecorationOnlyChapter &&
              block.blockId.isEmpty &&
              block.isDecoration &&
              !block.isTitleDecoration &&
              block.text.isEmpty &&
              block.runs.isEmpty),
    )) {
      return false;
    }
    for (final block in restored) {
      _addMeasured(block);
    }
    if (cacheEnabled) {
      final wasEncoded = encodedThrough == _encoded.length;
      _encoded.addAll(raw);
      _checkpointCursors.addAll(raw.map((row) => row['sourceCursor'] as int?));
      if (wasEncoded) encodedThrough = _encoded.length;
    }
    _cursor = cursor;
    _readyParagraphs.removeWhere((i, _) => i < cursor);
    _started = true;
    _exhausted = cursor >= content.blocks.length;
    _delivered = values.isEmpty ? null : values.last;
    return true;
  }

  @override
  bool has(int index) {
    if (index > _requested) _requested = index;
    if (!_started) {
      _started = true;
      // PDF的章节只是用于定位的物理页，不把“第N页”插入电子书正文。
      // 章题和短横线只给 TXT 补；其他格式尊重原书，不插入任何标题。
      if (_cursor == 0 &&
          includeChapterTitle &&
          options.insertChapterTitle &&
          content.pdfPage == null &&
          !_contentTitle &&
          chapter.title.trim().isNotEmpty) {
        _queue(measurer.measureChapterTitle(chapter.title), sourceCursor: null);
      }
    }
    while (_base + values.length <= index) {
      if (_exhausted) {
        _release();
        if (_base + values.length <= index) break;
        continue;
      }
      if (measurer.mathNeededAt(_cursor) != null || !_measureNext()) break;
    }
    return index >= _base && index < _base + values.length;
  }

  @override
  MeasuredBlock operator [](int index) {
    if (!has(index)) throw RangeError.index(index, values);
    return values[index - _base];
  }
}

/// 已测量、等待下一块决定「盒子最后一块」的块。
class _PendingBlock {
  const _PendingBlock(this.block, this.sourceCursor);
  final MeasuredBlock block;

  /// 断点里记录的正文游标；表格整组只有最后一块带游标。
  final int? sourceCursor;
}
