part of 'parallel_flow_layout.dart';

extension _FloatGroups on ParallelFlowLayout {
  void _collectGroups({required bool paginate}) {
    // 分页以原文块为单位。位于组内的断点必须先拆组，连续滚动则不拆。
    final breaks = tree.pageBreaks;
    bool hasBreak(int index) =>
        paginate &&
        breaks.isNotEmpty &&
        breaks[content.blocks[index].id]?.isNotEmpty == true;
    bool breaksInside(int first, int last) {
      if (!paginate || breaks.isEmpty) return false;
      for (var i = first; i <= last; i++) {
        final offsets = breaks[content.blocks[i].id];
        if (offsets != null && offsets.any((at) => i > first || at > 0)) {
          return true;
        }
      }
      return false;
    }

    final source = tree.source;
    if (source == null) return;
    final tableBlocks = {
      ...content.tables.expand((t) => t.blockIds),
      ...tree.captionBlockIds,
    };
    for (final parent in source.elements) {
      DisplayElement? previousImage;
      for (final id in parent.children) {
        final child = source.element(id)!;
        final index = child.firstBlock;
        final style = styles[child.styleId ?? 0];
        final singleImage =
            index != null &&
            child.lastBlock == index &&
            content.blocks[index].kind == BlockKind.image &&
            !tableBlocks.contains(content.blocks[index].id) &&
            !tree.hiddenBlocks.contains(index) &&
            style.block.position != PositionSpec.absolute &&
            (style.block.float == null || style.block.float == FloatSpec.none);
        if (!singleImage) {
          previousImage = null;
          continue;
        }
        final margin = style.block.margin?.top;
        final previous = previousImage?.firstBlock;
        if (previous != null &&
            previous + 1 == index &&
            !hasBreak(index) &&
            margin != null &&
            !margin.isAuto &&
            margin.resolve(
                  DisplayBoxLayout.context(
                    style,
                    options,
                    options.contentWidth,
                  ),
                ) <
                0 &&
            !groups.containsKey(previous)) {
          // 两个相邻的单图盒子可通过负上外边距叠放，例如封面压在书架上。
          // 把它们交给同一组绘制，分页与滚动才能留下相同的可见重叠部分。
          groups[previous] = [previousImage!, child];
          _overlappingImages.add(previous);
          previousImage = null;
        } else {
          previousImage = child;
        }
      }
      final first = parent.firstBlock, last = parent.lastBlock;
      if (first != null &&
          last != null &&
          first < last &&
          styles[parent.styleId ?? 0].block.position == PositionSpec.relative) {
        final images = <int, DisplayElement>{};
        void collect(DisplayElement e) {
          final position = styles[e.styleId ?? 0].block.position;
          if (position == PositionSpec.absolute) {
            final i = e.firstBlock;
            if (i != null &&
                i == e.lastBlock &&
                !tree.hiddenBlocks.contains(i) &&
                content.blocks[i].kind == BlockKind.image) {
              images[i] = e;
            }
          } else if (position == null || position == PositionSpec.static) {
            for (final id in e.children) {
              collect(source.element(id)!);
            }
          }
        }

        for (final id in parent.children) {
          collect(source.element(id)!);
        }
        if (images.isNotEmpty &&
            tree.chainOf(first).any((c) => c.elementId == parent.id) &&
            Iterable<int>.generate(last - first + 1, (i) => first + i).any(
              (i) => !images.containsKey(i) && !tree.hiddenBlocks.contains(i),
            ) &&
            !content.blocks
                .getRange(first, last + 1)
                .any((b) => tableBlocks.contains(b.id))) {
          _relativeImages[first] = (parent, images);
          groups[first] = images.values.toList();
        }
      }
      var pending = <DisplayElement>[];
      void flush() {
        if (pending.isNotEmpty) {
          final group = List<DisplayElement>.of(pending);
          groups.putIfAbsent(group.first.firstBlock!, () => group);
        }
        pending = [];
      }

      // 只有浮图的普通包装层也可以是这一排的起点。把浮图交给外层，
      // 后续同级正文才能绕排。带独立尺寸、装饰或 clear 的容器仍保持边界。
      Iterable<DisplayElement> children() sync* {
        for (final child in parent.children) {
          final e = source.element(child)!;
          if (_plainFloatWrapper(e)) {
            final inner = [for (final id in e.children) source.element(id)!];
            final columns = inner.where((n) => n.firstBlock != null);
            if (columns.isNotEmpty &&
                columns.first.firstBlock == e.firstBlock &&
                columns.last.lastBlock == e.lastBlock &&
                columns.every((n) => _side(n) != null)) {
              yield* inner;
              continue;
            }
          }
          yield e;
        }
      }

      for (final e in children()) {
        final computed = styles[e.styleId ?? 0];
        if (computed.block.clear != null &&
            computed.block.clear != ClearSpec.none) {
          flush();
        }
        final start = e.firstBlock, end = e.lastBlock;
        if (start == null || end == null || tree.hiddenBlocks.contains(start)) {
          continue;
        }
        // 浮动组只在同一页内绕排。合组后分页器只能看到首块的断点。
        if (hasBreak(start)) flush();
        final floated =
            _side(e) != null &&
            (e.tag == "table" || !breaksInside(start, end)) &&
            (e.tag != 'img' ||
                (content.blocks[start].kind == BlockKind.image &&
                    source.ownerOfBlock(start)?.id == e.id)) &&
            (e.tag == "table" && e.table != null ||
                (start == end &&
                    content.blocks[start].kind == BlockKind.image) ||
                computed.size.width?.isAuto == false) &&
            (e.tag == "table" ||
                !Iterable<int>.generate(
                  end - start + 1,
                  (i) => start + i,
                ).any((b) => tableBlocks.contains(content.blocks[b].id)));
        // 图旁的段落常被一个 div 包起来，例如人物名称、简介、武器三段。
        // 逐段沿用同一个浮动范围，容器本身仍保留在段落的样式链里。
        final prose = pending.isEmpty || floated
            ? const <DisplayElement>[]
            : _proseOf(e, tableBlocks);
        if (floated || prose.isNotEmpty) {
          if (floated &&
              (e.tag == 'table' || pending.firstOrNull?.tag == 'table')) {
            flush();
          }
          // 块区间不能交叉，正文之间也不能凭相邻元素关系被吞掉。
          if (pending.isNotEmpty &&
              (pending.last.lastBlock! + 1 != start ||
                  (floated && _side(pending.last) == null))) {
            flush();
          }
          if (floated) {
            pending.add(e);
          } else if (pending.isNotEmpty) {
            for (final part in prose) {
              if (hasBreak(part.firstBlock!)) break;
              pending.add(part);
            }
          }
        } else {
          flush();
        }
      }
      flush();
    }
  }

  // 常见的全书样式把 div 的边框、内外边距显式设为零。
  // 只有实际占位或独立绘制的外框才隔开浮图与后文。
  bool _plainFloatWrapper(DisplayElement e) {
    if (e.tag != 'div' ||
        e.children.isEmpty ||
        e.firstBlock == null ||
        e.lastBlock == null ||
        _side(e) != null) {
      return false;
    }
    final s = styles[e.styleId ?? 0];
    final box = s.box;
    final block = s.block;
    if (s.size.hasDimensions ||
        box.background != null ||
        box.shadow != null ||
        box.overflow != null ||
        (block.position != null && block.position != PositionSpec.static) ||
        (block.clear != null && block.clear != ClearSpec.none) ||
        (block.display != null && block.display != DisplaySpec.block)) {
      return false;
    }
    late final context = DisplayBoxLayout.context(
      s,
      options,
      options.contentWidth,
    );
    bool zero(Length? v) => v == null || !v.isAuto && v.resolve(context) == 0;
    bool noSpacing(Edges? edges) =>
        edges == null ||
        zero(edges.top) &&
            zero(edges.right) &&
            zero(edges.bottom) &&
            zero(edges.left);
    bool noLine(BorderSideSpec? side) =>
        side == null || !side.isVisible || zero(side.width);
    final border = box.border;
    return noSpacing(block.margin) &&
        noSpacing(box.padding) &&
        (border == null ||
            noLine(border.top) &&
                noLine(border.right) &&
                noLine(border.bottom) &&
                noLine(border.left));
  }

  List<DisplayElement> _proseOf(
    DisplayElement element,
    Set<String> tableBlocks,
  ) {
    final style = styles[element.styleId ?? 0].block;
    if (style.position == PositionSpec.absolute ||
        _side(element) != null ||
        (style.clear != null && style.clear != ClearSpec.none)) {
      return const [];
    }
    final start = element.firstBlock, end = element.lastBlock;
    if (start == null || end == null || tree.hiddenBlocks.contains(start)) {
      return const [];
    }
    if (start == end &&
        (const {'paragraph', 'heading'}.contains(element.role) ||
            (element.tag == 'div' &&
                tree.source!.ownerOfBlock(start)?.id == element.id)) &&
        !tableBlocks.contains(content.blocks[start].id) &&
        tree.emptyBefore(start).isEmpty &&
        (content.blocks[start].kind == BlockKind.paragraph ||
            content.blocks[start].kind == BlockKind.heading)) {
      return [element];
    }
    if (element.tag != 'div') return const [];
    final source = tree.source!;
    final children = [
      for (final id in element.children)
        if (source.element(id)!.firstBlock != null) source.element(id)!,
    ];
    final parts = [
      for (final child in children) ..._proseOf(child, tableBlocks),
    ];
    // 包装层有图片、表格或直接文字时不能跨过去吞掉其位置。
    if (parts.length != end - start + 1 ||
        parts.indexed.any((part) => part.$2.firstBlock != start + part.$1)) {
      return const [];
    }
    return parts;
  }
}
