part of 'block_measure.dart';

extension MathBlockMeasurement on BlockMeasurer {
  /// 长段滚动分批时不能切进公式内部，否则两批都会退回普通文字绘制。
  int inlineSafeEnd(ContentBlock block, int end) {
    final tree = displayTree ?? formulaTree;
    final index = tree?.blockIndexById[block.id];
    final source = tree?.source;
    if (index == null || source == null) return end;
    for (final ruby in RubySource.of(source, index)) {
      if (ruby.start < end && end < ruby.end) end = ruby.end;
    }
    if (tree!.formulas.isEmpty) return end;
    for (final e in tree.formulaElementsByBlock[index] ?? const []) {
      if (!tree.formulas.containsKey(e.id)) continue;
      for (final range in e.ranges.where((r) => r.block == index)) {
        if (range.start < end && end < range.end) end = range.end;
      }
    }
    return end;
  }

  bool _startsDisplayFormula(ContentBlock block, int offset) {
    final tree = displayTree ?? formulaTree;
    final index = tree?.blockIndexById[block.id];
    final source = tree?.source;
    if (source == null || index == null) return false;
    // 长章测量每一段时只查所属块，避免反复扫全章元素找公式。
    final starts = _displayFormulaStarts ??= () {
      final result = <int, Set<int>>{};
      for (final element in source.elements) {
        final xml = element.math;
        if (xml == null || !_displayFormula(xml)) continue;
        for (final range in element.ranges) {
          (result[range.block] ??= {}).add(range.start);
        }
      }
      return result;
    }();
    return starts[index]?.contains(offset) ?? false;
  }

  /// 转换只发生在异步准备阶段。树同时供普通正文、引用和表格单元格测量使用。
  Future<void> prepareMath(ChapterContent content) =>
      _mathPreparation ??= _prepareFormulas(content);

  /// 从分段开头顺排时，转换后文公式与排前文可以同时进行。整章计页、滚动仍等齐。
  /// 竖排取下一段首屏时也可先排表格、并排图文之前的普通内容。
  Future<void>? startPageMath(
    ChapterContent content, {
    bool allowGroupedPrefix = false,
  }) {
    _mathPreparation ??= _prepareFormulas(
      content,
      allowPrefix: true,
      allowGroupedPrefix: allowGroupedPrefix,
    );
    return pendingFormulaBlock == null ? _mathPreparation : null;
  }

  int? get pendingFormulaBlock => _firstPendingFormula;

  Future<void>? mathNeededAt(int block) {
    final first = _firstPendingFormula;
    return first != null && block >= first ? _mathPreparation : null;
  }

  Future<void> _prepareFormulas(
    ChapterContent content, {
    bool allowPrefix = false,
    bool allowGroupedPrefix = false,
  }) async {
    final source = displayTree?.source, renderer = MathTypesetting.renderer;
    if (source == null || renderer == null) return;
    var elements = source.elements.where((e) => e.math != null);
    if (allowPrefix &&
        displayTree!.emptyGrids.isEmpty &&
        (allowGroupedPrefix ||
            content.tables.isEmpty && displayTree!.flows.isEmpty)) {
      elements = elements.toList(growable: false);
      if (elements.isEmpty) return;
      // 元素可能嵌套且覆盖多块，不能假设首个元素就对应最靠前的原文。
      var first = content.blocks.length;
      for (final e in elements) {
        if (e.ranges.isEmpty) first = math.min(first, e.anchor);
        for (final r in e.ranges) {
          first = math.min(first, r.block);
        }
      }
      // 表格从首格开始测量整表，并排内容也可能一次读取后面的文字。
      // 只交付这些组之前已经排完的页。无法定位表格时保持原来的完整等待。
      if (allowGroupedPrefix) {
        for (final table in content.tables) {
          final start = displayTree!.blockIndexById[table.blockIds.firstOrNull];
          first = math.min(first, start ?? 0);
        }
        for (final start in displayTree!.flows.keys) {
          first = math.min(first, start);
        }
      }
      if (first > 0 && first < content.blocks.length) {
        _firstPendingFormula = first;
      }
    }
    // 有足够的公式连续处理两批，且整段都必须等公式时，才让读写与转换重叠。
    // 允许先翻前几页时保持原上限，避免后文读写集中挤在翻页动画里。
    var maxInFlight = 3;
    if (renderer is QueuedFormulaRenderer &&
        renderer.maxPending > maxInFlight &&
        _firstPendingFormula == null &&
        displayTree!.formulaElementsByBlock.isNotEmpty) {
      if (elements is! List) elements = elements.toList(growable: false);
      if (elements.length >= renderer.maxPending * 2) {
        maxInFlight = renderer.maxPending;
      }
    }
    final running = <(int, Future<RenderedFormula?>)>[];
    // 同段重复符号只取一次固有尺寸，字号、基线和所在字位仍由各处分别计算。
    // 只复用成功结果。失败不占位置，后文遇到相同公式时仍可重试。
    late final converted = <String, RenderedFormula>{};
    Future<RenderedFormula?> convert(String xml) async {
      try {
        return converted[xml] ??= await renderer.render(xml);
      } on Object catch (error, stack) {
        // 单个公式无效时仍显示其原文，不把整章变成错误页面。
        AppErrors.report(error, stack, operation: '数学公式转换失败', notify: false);
        return null;
      }
    }

    Future<void> takeFirst() async {
      final (id, work) = running.removeAt(0);
      final formula = await work;
      if (formula != null) displayTree!.formulas[id] = formula;
    }

    for (final e in elements) {
      var parent = e.parent;
      var nested = false;
      while (parent != null) {
        final p = source.element(parent)!;
        if (p.math != null) {
          nested = true;
          break;
        }
        parent = p.parent;
      }
      if (nested) continue;
      final blockIndex = e.ranges.firstOrNull?.block ?? e.anchor;
      if (blockIndex >= content.blocks.length) continue;
      running.add((e.id, convert(e.math!)));
      if (running.length == maxInFlight) await takeFirst();
    }
    while (running.isNotEmpty) {
      await takeFirst();
    }
    _firstPendingFormula = null;
  }

  double _formulaEm(ContentBlock block, int? styleId) {
    final style = ResolvedRunStyle.fromStyle(
      styleTable?[styleId ?? 0] ?? ComputedStyle.empty,
    );
    final font = options
        .textStyleFor(
          block.kind,
          level: block.level,
          sizeScale: style.sizeScale,
          hasFontSize: style.hasFontSize,
        )
        .fontSize!;
    return options.textScaler.scale(font);
  }

  List<_InlineSpec> _formulasFor(
    ContentBlock block,
    int sourceOffset,
    int prefix,
    double width,
    double height,
  ) {
    final tree = displayTree ?? formulaTree;
    final index = tree?.blockIndexById[block.id];
    if (tree == null || index == null || tree.formulas.isEmpty) return const [];
    final elements = tree.formulaElementsByBlock[index];
    if (elements == null) return const [];
    final result = <_InlineSpec>[];
    for (final e in elements) {
      final f = tree.formulas[e.id];
      if (f == null || tree.hiddenElements.contains(e.id)) continue;
      final ranges = e.ranges.where((r) => r.block == index);
      final from = ranges.map((r) => r.start).reduce(math.min) - sourceOffset;
      final end = ranges.map((r) => r.end).reduce(math.max) - sourceOffset;
      if (from < 0 || end > block.runLength || from >= end) continue;
      final em = _formulaEm(block, e.styleId);
      final scale = math.min(em, math.min(width / f.width, height / f.height));
      result.add(
        _InlineSpec(
          offset: from + prefix,
          size: Size(f.width * scale, f.height * scale),
          resourcePath: f.resource,
          blockDisplay: _displayFormula(e.math!),
          formula: FormulaGeometry(
            end: end + prefix,
            baseline: f.baseline * scale,
          ),
        ),
      );
    }
    return result;
  }

  bool _displayFormula(String xml) =>
      RegExp(r'''\bdisplay\s*=\s*["']block["']''').hasMatch(xml);
}
