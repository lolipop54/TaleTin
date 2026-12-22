part of 'parallel_flow_layout.dart';

extension FloatPageReflow on ParallelFlowLayout {
  /// 图的位置在缩图、整组换页后才确定。先独立排图和图注，再让正文逐行
  /// 使用所在页的剩余宽度。只改分页器手中的组副本，滚动和测量缓存仍用连续坐标。
  List<List<PageFragment>>? pagesBesideFloats(
    List<MeasuredBlock> group,
    BlockMeasurer source,
    double firstTop,
  ) {
    final height = options.contentHeight;
    if (group.length < 2 || firstTop + tableHeight(group) <= height + .1) {
      return null;
    }
    final start = tree.blockIndexById[group.first.blockId];
    final elements = groups[start];
    if (start == null ||
        elements == null ||
        _side(elements.first) == null ||
        elements.first.tag == 'table' ||
        _relativeImages.containsKey(start) ||
        _overlappingImages.contains(start)) {
      return null;
    }
    final columns = elements.takeWhile((e) => _side(e) != null).toList();
    final prose = columns.last.lastBlock! + 1 - start;
    if (prose >= group.length) return null;

    final parent = DisplayBoxLayout.resolve(
      tree
          .chainOf(start)
          .takeWhile((c) => c.elementId != columns.first.id)
          .toList(),
      styles,
      options,
      tree: tree,
    );
    final pages = parallelFlowPages(group.sublist(0, prose), firstTop, height);
    final floats = _pageFloats(columns, group, start, pages, parent.left);
    final measurer = source.withOptions(options, normalFlow: false);
    // 取原段距时用原来的块底，计算下一段位置时用重新断行后的块底。
    // 页底空白只影响落纸位置，不能撑高作者设置的定高容器。
    var bottom = firstTop, previousEnd = 0.0, continuous = 0.0;
    for (var i = prose; i < group.length; i++) {
      final original = group[i];
      final gap = original.tableTop - previousEnd;
      previousEnd = original.tableTop + original.height;
      final top = bottom + gap;
      continuous += gap;
      final tops = <double>[];
      var block = original;
      if (!_fitsPageWidths(block, top, parent, floats, tops)) {
        tops.clear();
        final text = content.blocks[start + i];
        final natural = _measure(measurer, text);
        final (wrapped, _, left, right) = measurer.wrapBesideFloats(
          text,
          natural,
          floats,
          parentLeft: parent.left,
          parentWidth: parent.width,
          paragraphTop: top,
          withIndent:
              options.settings.indent && text.kind == BlockKind.paragraph,
          pages: (height: height, tops: tops),
        );
        block = _placeProse(
          wrapped,
          original.tableId!,
          parent.left + left,
          continuous,
          right - left,
        );
      } else if (continuous != original.tableTop) {
        block = _placeProse(
          original,
          original.tableId!,
          original.tableBounds!.left,
          continuous,
          original.tableBounds!.width,
        );
      }
      group[i] = block;
      continuous += block.height;
      for (final (line, y) in tops.indexed) {
        final page = math.max(0, ((y + .01) / height).floor());
        while (pages.length <= page) {
          pages.add([]);
        }
        final extent = parallelLineHeight(block, line);
        pages[page].add(
          PageFragment(
            block: block,
            lineFrom: line,
            lineTo: line + 1,
            y: y - page * height,
            height: extent,
          ),
        );
        bottom = y + extent;
      }
    }
    return pages;
  }

  // 同一浮框中的图片和多段图注共用外框。图注换页的空隙只延长该框，
  // 最后一页的下外距不能单独延伸到没有图片和图注的新页。
  List<FloatFootprint> _pageFloats(
    List<DisplayElement> columns,
    List<MeasuredBlock> group,
    int start,
    List<List<PageFragment>> pages,
    double parentLeft,
  ) {
    final first = <MeasuredBlock, double>{}, last = <MeasuredBlock, double>{};
    final height = options.contentHeight;
    for (final (page, fragments) in pages.indexed) {
      for (final f in fragments) {
        final y = page * height + f.y;
        first[f.block] ??= y;
        last[f.block] = y + f.height;
      }
    }
    final floats = <FloatFootprint>[];
    for (final column in columns) {
      final head = group[column.firstBlock! - start];
      final tail = group[column.lastBlock! - start];
      final bounds = head.tableBounds!;
      final top = first[head]! - (head.tableTop - bounds.top);
      final end = last[tail]!;
      final margin = bounds.bottom - tail.tableTop - tail.height;
      final bottom = math.min(
        end + margin,
        ((end - .001) / height).ceil() * height,
      );
      floats.add((
        right: _side(column)!,
        bounds: Rect.fromLTRB(
          bounds.left - parentLeft,
          top,
          bounds.right - parentLeft,
          bottom,
        ),
      ));
    }
    return floats;
  }

  // 大多数行即使换了页，可用宽度仍相同，直接复用原来的字距和断点。
  bool _fitsPageWidths(
    MeasuredBlock block,
    double top,
    DisplayBoxLayout parent,
    List<FloatFootprint> floats,
    List<double> tops,
  ) {
    for (final (i, line) in block.lines.indexed) {
      final extent = parallelLineHeight(block, i);
      top = parallelLineTop(top, extent, options.contentHeight);
      final band = floatLineInterval(
        floats,
        parent.width,
        top + (i == 0 ? block.bodyTop : 0),
        height: line.height,
      );
      final old = line.floatInterval;
      final left = old?.left ?? block.tableBounds!.left;
      final right = old?.right ?? block.tableBounds!.right;
      if ((parent.left + band.left - left).abs() > .001 ||
          (parent.left + band.right - right).abs() > .001) {
        return false;
      }
      tops.add(top);
      top += extent;
    }
    return true;
  }
}
