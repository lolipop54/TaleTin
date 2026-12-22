part of 'vertical_paginator.dart';

/// 先按局部书写方向和容器净尺寸测量，再交给竖列、横排段或表格分页。
extension _VerticalLocalLayout on VerticalPaginator {
  // pre 只表示保留源码的行和空白，只有书中明确指定局部横排才切换方向。
  bool _localHorizontal(int index) {
    final chain = composer.tree.source?.chainOfBlock(index) ?? const [];
    return chain.reversed
            .where(
              (e) => e.ownWritingMode && e.tag != 'body' && e.tag != 'html',
            )
            .firstOrNull
            ?.writingMode ==
        'horizontal-tb';
  }

  Future<void> _placeText(int index, double size) async {
    final block = composer.content.blocks[index];
    final units = await _withImages(index, size, wrap: true);
    final strings = [for (final unit in units) unit.text];
    final em =
        block.kind == BlockKind.codeBlock &&
            units.isNotEmpty &&
            block.runs.isNotEmpty
        ? composer.options.textScaler.scale(
            composer.measurer
                    .runForLayout(block, block.runs.first)
                    .style
                    .fontSize ??
                size,
          )
        : size;
    final columns = _placeColumns(index, block, units, strings, em).iterator;
    if (columns.moveNext()) _continuation = columns;
  }

  Future<List<VerticalUnit>> _withImages(
    int index,
    double size, {
    bool wrap = false,
    bool composeBoxes = true,
  }) async {
    // 题图、图注和局部组合会预读后面的块，按实际读取的位置等公式。
    if (composer.measurer.mathNeededAt(index) case final work?) await work;
    // 先确定整段（含注音或表格）的字体和度量，再写入页面。只重算遇到新缺字的段落。
    while (true) {
      final units = verticalMediaUnits(
        composer,
        index,
        size,
        _mediaSize,
        authoredVertical: authoredVertical,
        table: !wrap,
      );
      final font = composer.font;
      if (font == null || !font.needsFallback) {
        if (wrap && composeBoxes && !authoredVertical) {
          _inlineBoxes(index, units, size);
        }
        return units;
      }
      await font.loadPending();
    }
  }

  // 只借用段内横排，分页与原文位置仍由竖排页决定。页尾太窄则从新栏开始，
  // 续页沿用首次测量的净宽和行界，原文换行符算在前一行内。
  Iterable<int> _horizontal(int index, double size) sync* {
    if (_exclusions.isNotEmpty ||
        (_available < math.min(viewport.width * .72, size * 20) &&
            _start != null)) {
      _nextBand();
    }
    var width = _available;
    var region = HorizontalRegion(composer, index, width);
    // 短题记只占所需宽度，余下空间留给后续竖列。
    if (region.measured.lines.length == 1 &&
        region.box == null &&
        composer.content.blocks[index].kind != BlockKind.codeBlock) {
      final compact = math.min(
        width,
        region.measured.lines.single.width.ceilToDouble() + size * .5,
      );
      if (compact < width) {
        final fit = HorizontalRegion(composer, index, compact);
        if (fit.measured.lines.length == 1) {
          width = compact;
          region = fit;
        }
      }
    }
    final measured = region.measured;
    final box = region.box;
    final lines = measured.lines;
    if (lines.isEmpty) return;
    for (var i = 0; i < lines.length;) {
      final area = _bandRect;
      final first = i == 0;
      final x = _right - width;
      final head = first
          ? math.min(area.height * .2, box?.insetTop ?? 0.0)
          : 0.0;
      final foot = math.min(area.height * .2, box?.insetBottom ?? 0.0);
      var y = area.top + head;
      // 续页开头的空行必须能和下一条文字一起放下，不单独生成只有空白的页面。
      var gap = 0.0;
      while (i < lines.length && lines[i].isDisplayBlank) {
        gap += lines[i++].height;
      }
      if (i < lines.length && y + gap + lines[i].height <= area.bottom) {
        y += gap;
      }
      final from = i;
      while (i < lines.length) {
        final h = lines[i].height;
        if (i > from &&
            y + h + (i == lines.length - 1 ? foot : 0) > area.bottom + .001) {
          break;
        }
        if (lines[i].isDisplayBlank) {
          y += h;
          i++;
          continue;
        }
        final piece = region.piece(
          i,
          Offset(x, y),
          math.min(h, area.bottom - y),
        );
        _appendPiece(piece);
        y += h;
        i++;
      }
      final last = i == lines.length;
      if (box != null) {
        _locals.add((
          rect: Rect.fromLTRB(
            x,
            area.top,
            _right,
            math.min(y + (last ? foot : 0), area.bottom),
          ),
          box: box,
          top: first,
          bottom: last,
          left: true,
          right: true,
        ));
      }
      _right -= width;
      if (!last) {
        final sealed = firstPage + pages.length;
        _nextBand();
        if (firstPage + pages.length != sealed) yield firstPage + pages.length;
      }
    }
  }

  // caption 可以出现在行之前。按出版物声明移动它，保留原块的定位和选文。
  void _prepareTableCaptions() {
    if (composer.tree.captionBlockIds.isEmpty) return;
    for (final node in composer.tree.nodes) {
      final parent = node.parent?.element;
      final ordinal = parent?.table;
      if (node.element.role != 'caption' ||
          ordinal == null ||
          ordinal < 0 ||
          ordinal >= composer.content.tables.length) {
        continue;
      }
      final side =
          composer.styles?[node.element.styleId ?? 0].table.captionSide ??
          composer.styles?[parent!.styleId ?? 0].table.captionSide;
      final table = composer.content.tables[ordinal];
      if (table.blockIds.isEmpty) continue;
      if (!authoredVertical && (side == 'left' || side == 'right')) {
        final ids = composer.tree.blocksOf(node).toList();
        final index = ids.length == 1
            ? composer.tree.blockIndexById[ids.single]
            : null;
        if (index != null &&
            !composer.tree.hiddenBlocks.contains(index) &&
            !_sideCaptions.containsKey(table)) {
          _sideCaptions[table] = (index: index, before: side == 'left');
          _deferredTableCaptions.add(index);
          continue;
        }
      }
      final captions = side == 'bottom' || side == 'right'
          ? _trailingCaptions
          : _leadingCaptions;
      for (final id in composer.tree.blocksOf(node)) {
        final i = composer.tree.blockIndexById[id];
        if (i == null || composer.tree.hiddenBlocks.contains(i)) continue;
        (captions[table] ??= []).add(i);
        _deferredTableCaptions.add(i);
      }
    }
  }

  // 前题先预留位置，确定首组表行能放下再落笔。后题也按页让出，
  // 避免后台计页一次耗尽整个长标题。
  Stream<void> _placeCaptionBlock(
    int index, [
    List<VerticalUnit>? prepared,
  ]) async* {
    final block = composer.content.blocks[index];
    final size = composer.sizeOf(block);
    final units = prepared ?? await _withImages(index, size);
    if (units.isEmpty) return;
    _begin(index);
    for (final _ in _placeColumns(index, block, units, [
      for (final u in units) u.text,
    ], size)) {
      yield null;
    }
    if (_hasTail) {
      for (final _ in _blockRules(_cursor, closing: true)) {
        yield null;
      }
    }
    _finish();
  }

  double _tableCaptionReserve(int index, List<VerticalUnit> units) {
    if (units.isEmpty) return 0;
    final block = composer.content.blocks[index];
    final size = composer.sizeOf(block);
    final flow = VerticalFlow(
      composer,
      index,
      _rawBand.size,
      rotate: !authoredVertical,
      local: false,
    );
    final style = composer
        .styles?[composer.tree.authorStyleIdFor(index) ?? block.styleId ?? 0];
    final settings = composer.options.settings;
    final lineHeight = style?.text.lineHeight?.resolvePx(
      fontSize: size,
      rootFontSize: composer.fontSize,
    );
    final strings = [for (final u in units) u.text];
    var used = flow.leading + flow.trailing;
    for (var i = 0; i < units.length && used < viewport.width;) {
      final fit = fitVerticalColumn(
        units,
        strings,
        i,
        flow.content(_rawBand).height,
        justify: false,
      );
      i = fit.next;
      used += _columnMetrics(index, units, fit, size, lineHeight).step;
    }
    if (style?.block.margin == null &&
        !composer.tree.frameLabels.contains(index)) {
      used += size * settings.paragraphGapEm;
    }
    return math.max(used, flow.minWidth);
  }

  Stream<void> _tableSteps(ContentTable table) async* {
    yield* _placeTable(table);
    for (final index in _trailingCaptions[table] ?? const <int>[]) {
      yield* _placeCaptionBlock(index);
    }
  }

  Stream<void> _placeTable(ContentTable table) async* {
    _clearFloats(ClearSpec.both);
    if (_tableView != null) _flush();
    final first = composer.tree.blockIndexById[table.blockIds.first]!;
    final last = composer.tree.blockIndexById[table.blockIds.last];
    final element = composer.tree.source
        ?.chainOfBlock(first)
        .where((e) => e.role == 'table')
        .firstOrNull;
    if (element != null && composer.tree.hiddenElements.contains(element.id)) {
      return;
    }
    final side = authoredVertical
        ? null
        : composer.styles?[element?.styleId ?? 0].block.float;
    final label = _sideCaptions[table];
    final before = label?.before == true;
    var extent = 0.0;
    var labelWidth = 0.0;
    _CaptionBox? labelBox;
    var labelUnits = const <VerticalUnit>[];
    // 横排左、右侧题随表格转到上、下侧。过长时沿用普通表题的断列和分页。
    if (label != null) {
      final b = composer.content.blocks[label.index];
      labelWidth = composer.sizeOf(b);
      labelUnits = await _withImages(label.index, labelWidth);
      labelBox = _CaptionBox(
        composer,
        label.index,
        labelWidth,
        _rawBand.height,
        authoredVertical,
      );
      // 侧表题的行高控制横向占位，字形仍按原来的字号测量。
      final textStyle =
          composer.styles?[composer.tree.authorStyleIdFor(label.index) ??
              b.styleId ??
              0];
      final pitch = textStyle?.text.lineHeight?.resolvePx(
        fontSize: labelWidth,
        rootFontSize: composer.fontSize,
      );
      labelWidth = math.max(math.max(labelWidth, pitch ?? 0), labelBox.minimum);
      final textLength = labelUnits.fold(0.0, (x, u) => x + u.advance);
      final length = labelBox.length.use(textLength);
      final natural = length + labelBox.edges.vertical;
      final band = VerticalFlow(
        composer,
        first,
        _rawBand.size,
        rotate: true,
        local: false,
        tableEnd: last,
      ).content(_rawBand);
      if (length + .001 >= textLength &&
          natural > 0 &&
          natural + labelWidth * .5 <= band.height * .4 &&
          _available >= labelWidth + labelBox.edges.horizontal &&
          !labelUnits.any((u) => u.text == '\n' || u.ink is VerticalMediaInk)) {
        extent = natural + labelWidth * .5;
      } else if (before) {
        (_leadingCaptions[table] ??= []).add(label.index);
      } else {
        (_trailingCaptions[table] ??= []).add(label.index);
      }
    }
    final opening = <int, List<VerticalUnit>>{};
    var reserve = 0.0;
    for (final i in _leadingCaptions[table] ?? const <int>[]) {
      final units = await _withImages(
        i,
        composer.sizeOf(composer.content.blocks[i]),
      );
      opening[i] = units;
      reserve += _tableCaptionReserve(i, units);
    }
    final preview = VerticalFlow(
      composer,
      first,
      _rawBand.size,
      rotate: !authoredVertical,
      local: false,
      tableEnd: last,
    );
    final width = math.max(
      1.0,
      viewport.width - preview.leading - preview.trailing,
    );
    // 表题本身跨页时，先排完它，用最后一页的实际余宽算接下来能放几行。
    if (reserve >= width) {
      for (final entry in opening.entries) {
        yield* _placeCaptionBlock(entry.key, entry.value);
      }
      opening.clear();
      reserve = 0;
    }
    final room = width - (viewport.width - _right) - reserve;

    final horizontal = <String, HorizontalRegion>{};
    final fontSize = composer.fontSize * .88;
    final id = table.blockIds.first;
    final prepared = <String, VerticalCellText>{};
    var batch = 0;
    for (final blockId in table.blockIds) {
      if (batch++ == 32) {
        batch = 1;
        yield null;
      }
      final index = composer.tree.blockIndexById[blockId];
      // 隐藏的独立图或子段落不参与格子测量，空单元格仍由表格保留。
      if (index == null || composer.tree.hiddenBlocks.contains(index)) continue;
      if (_localHorizontal(index)) {
        horizontal[blockId] = HorizontalRegion(
          composer,
          index,
          math.min(width, fontSize * 14),
        );
      }
      prepared[blockId] = (
        blockId: blockId,
        units: horizontal.containsKey(blockId)
            ? const <VerticalUnit>[]
            : await _withImages(index, fontSize),
        justify: _justifies(index),
      );
    }
    final iterator = verticalTablePages(
      table,
      composer.tree,
      composer.styles,
      Size(width, preview.content(_rawBand).height - extent),
      fontSize,
      (cell) => [for (final id in cell.blocks) ?prepared[id]],
      // 列宽分配后才知道格内可用长度，百分比不能以整张纸作为参照。
      fitBoxes: authoredVertical || composer.tree.inlineLayoutCandidates.isEmpty
          ? null
          : (raw, length) {
              final at = composer.tree.blockIndexById[raw.blockId]!;
              if (!composer.tree.inlineLayoutCandidates.containsKey(at)) {
                return raw;
              }
              final units = List<VerticalUnit>.of(raw.units);
              _inlineBoxes(at, units, fontSize, cellLength: length);
              return (blockId: raw.blockId, units: units, justify: raw.justify);
            },
      firstWidth: room,
      captionWidth: reserve,
      horizontal: horizontal,
      options: composer.options,
    ).iterator;
    // 提前看一页判断浮表和续框。测量中的暂停点不能被当成空白页。
    var more = iterator.moveNext();
    while (more && iterator.current == null) {
      yield null;
      more = iterator.moveNext();
    }
    if (more &&
        _start != null &&
        iterator.current!.bounds.width > room + .001) {
      _flush();
      yield null;
    }
    for (final entry in opening.entries) {
      yield* _placeCaptionBlock(entry.key, entry.value);
    }
    if (!more) return;
    _begin(first, tableEnd: last);
    if (_start != null && iterator.current!.bounds.width > _available + .001) {
      _nextBand();
      yield null;
    }
    var firstPart = true;
    while (true) {
      final page = iterator.current!;
      more = iterator.moveNext();
      while (more && iterator.current == null) {
        yield null;
        more = iterator.moveNext();
      }
      final area = _bandRect;
      final bounds = page.bounds;
      final active = firstPart && !more && page.view == null;
      final float =
          active &&
          (side == FloatSpec.left || side == FloatSpec.right) &&
          bounds.height + extent + composer.fontSize * 4 <= area.height &&
          _flow!.layers.isEmpty;
      final offset = float
          ? (side == FloatSpec.right
                ? area.bottom - bounds.bottom - extent
                : area.top - bounds.top)
          : area.top;
      final origin = Offset(_right - width, offset + (before ? extent : 0));
      void placeLabel() {
        if (label == null || !firstPart || extent == 0 || labelBox == null) {
          return;
        }
        final frame = labelBox;
        final half = (labelWidth + frame.edges.horizontal) / 2;
        final x = bounds
            .shift(origin)
            .center
            .dx
            .clamp(half, viewport.width - half);
        final top = before
            ? bounds.top + origin.dy - extent
            : bounds.bottom + origin.dy + labelWidth * .5;
        final outer = Rect.fromLTWH(
          x - half,
          top,
          2 * half,
          extent - labelWidth * .5,
        );
        frame.paint(_locals, outer);
        final body = frame.edges.deflateRect(outer);
        final extra = math.max(
          0.0,
          body.height - labelUnits.fold(0.0, (s, u) => s + u.advance),
        );
        final rect = body.translate(0, extra * frame.fraction);
        final id = composer.content.blocks[label.index].id;
        _fragments.add(PageFragment.whole(blocks[label.index], y: top));
        final fit = fitVerticalColumn(
          labelUnits,
          [for (final u in labelUnits) u.text],
          0,
          extent,
          justify: false,
        );
        for (final p in verticalColumnPieces(id, labelUnits, rect, fit: fit)) {
          _appendPiece(p);
        }
      }

      if (before) placeLabel();
      VerticalPiece move(VerticalPiece p) => (
        blockId: p.blockId,
        start: p.start,
        end: p.end,
        gapBefore: p.gapBefore,
        rect: p.rect.shift(origin),
        ink: p.ink,
      );
      final view = page.view;
      _tableView = view == null
          ? null
          : (preview: view.preview.shift(origin), scale: view.scale);
      for (final piece in page.pieces) {
        _appendPiece(move(piece));
      }
      _start ??= PageAnchor(blockId: id, utf16Offset: 0);
      _end ??= _start;
      _appendGrid(page, origin);
      for (final piece in page.repeated) {
        _appendPiece(move(piece), repeat: true);
      }
      if (!before) placeLabel();
      firstPart = false;
      _flow!.placed = true;
      // 外框止于最后一行实际边缘，表格结束后仍可接排正文。
      final startX = _right;
      _right = origin.dx + bounds.left;
      final wrapped = _flow!.layers.isNotEmpty;
      final endOfRows = _right;
      if (!more && _hasTail) {
        for (final _ in _blockRules(_cursor, closing: true)) {
          yield null;
        }
      }
      _finish(more: more);
      if (float) {
        final gap = fontSize * .5;
        final top = side == FloatSpec.left;
        final used = bounds.height + extent + gap;
        _exclusions.add(
          Rect.fromLTRB(
            _right - gap,
            top ? _rawBand.top : area.bottom - used,
            startX,
            top ? area.top + used : _rawBand.bottom,
          ),
        );
        _right = startX;
        break;
      }
      if (!more && !wrapped && view == null && _available >= fontSize * 1.5) {
        _right -= fontSize * .5;
        break;
      }
      _flush(nextEdge: more && !wrapped ? endOfRows : null);
      if (!more) break;
      yield null;
      _right = _flow!.begin(viewport.width);
    }
  }

  void _appendGrid(VerticalTablePage page, Offset origin) {
    for (final c in page.cells) {
      _cells.add((
        row: c.row,
        column: c.column,
        header: c.header,
        background: c.background,
        styled: c.styled,
        rect: c.rect.shift(origin),
      ));
    }
    for (final f in page.frames) {
      _locals.add((
        box: f.box,
        rect: f.rect.shift(origin),
        top: f.top,
        bottom: f.bottom,
        left: f.left,
        right: f.right,
      ));
    }
  }
}
