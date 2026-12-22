import 'dart:async';

import '../../../domain/services/layout_checkpoint_store.dart';

import 'dart:math' as math;

import 'package:direct_read_rust/direct_read_rust.dart'
    show NativeSectionStyles;

import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../../../domain/models/content_table.dart';
import '../../../domain/models/display_source_index.dart';
import '../../../domain/models/locator.dart';
import '../../styles/css_layout_styles.dart';
import '../../styles/property_parsers.dart';
import '../../styles/style_value.dart';
import '../../styles/computed_style.dart' show ComputedStyle;
import '../block_measure.dart';
import '../box_size_resolver.dart';
import '../block_measurement_cache.dart';
import '../../normalization/content_fingerprint.dart';
import '../../../platform/channels/reading_fonts.dart';
import '../english_hyphenation.dart';
import '../book_background.dart';
import '../book_image_fit.dart';
import '../display_position.dart';
import '../display_box_layout.dart';
import '../chapter_layout.dart' show ChapterLayout, spreadChapterStarts;
import '../../styles/style_box_value.dart' show PositionSpec;
import '../compact_image_policy.dart';
import '../../styles/style_box_value.dart' show ClearSpec, FloatSpec;
import 'vertical_balance.dart';
import 'vertical_frames.dart';
import '../vertical_margins.dart';
import 'vertical_horizontal.dart';
import 'vertical_media.dart';
import '../chapter_layout.dart' show LayoutCancelled, LayoutToken;
import '../chapter_paginator.dart';
import '../layout_options.dart';
import '../display_tree.dart' show DisplayNode;
import '../measured_block.dart';
import '../resolve_block_box.dart';
import '../run_style_resolver.dart';
import 'vertical_columns.dart';
import 'vertical_code.dart';
import 'vertical_composer.dart';
import 'vertical_font.dart';
import 'vertical_images.dart';
import 'vertical_page.dart';
import 'vertical_table.dart';
import 'vertical_typesetting.dart';
import 'writing_direction.dart';

part 'vertical_bands.dart';
part 'vertical_local_layout.dart';
part 'vertical_caption_box.dart';
part 'vertical_restart.dart';
part 'vertical_inline_box.dart';
part 'vertical_text_float.dart';
part 'vertical_place_columns.dart';
part 'vertical_illustrations.dart';
part 'vertical_picture_groups.dart';
part 'vertical_title.dart';
part 'vertical_sections.dart';
part 'vertical_pagination_rules.dart';

Future<
  ({List<PageSlice> pages, List<MeasuredBlock> blocks, ChapterContent content})
>
paginateVertical(
  ChapterContent content,
  LayoutOptions options, {
  LayoutToken? token,
  String title = '',
  VerticalMeasurements? measurements,
}) async {
  final paginator = await VerticalPaginator.open(
    content,
    options,
    title: title,
    measurements: measurements,
  );
  try {
    final batch = Stopwatch()..start();
    while (!paginator.complete) {
      if (token?.isCancelled == true) throw const LayoutCancelled();
      await paginator.step();
      if (batch.elapsedMicroseconds >= 2000) {
        await Future<void>.delayed(Duration.zero);
        batch.reset();
      }
    }
    if (token?.isCancelled == true) throw const LayoutCancelled();
    return (
      content: paginator.composer.content,
      pages: List<PageSlice>.unmodifiable(paginator.pages),
      blocks: List<MeasuredBlock>.unmodifiable(paginator.blocks),
    );
  } finally {
    paginator.close();
  }
}

/// 同一个分页器既支持整章导出，也支持阅读时按段推进。只交付已经封口的页。
class VerticalPaginator {
  static Future<VerticalPaginator> open(
    ChapterContent content,
    LayoutOptions options, {
    String title = '',
    VerticalMeasurements? measurements,
    VerticalCountFont? countFont,
    VerticalPaginator? previousSection,
    bool fromStart = false,
    NativeSectionStyles? sectionStyles,
  }) async {
    // 整章、分批和滚动共用这一个入口。先按版心和主题计算样式，再建显示树。
    await EnglishHyphenation.prepare();
    content = CssLayoutStyles.resolve(
      content,
      options,
      sectionStyles: sectionStyles,
    );
    final shared = countFont == null
        ? previousSection?._fontForNextSection(options)
        : null;
    final font =
        shared ??
        await (countFont?.load ?? VerticalFont.load)(
          options.settings.fontFamily,
          options.settings.fontWeight,
        );
    try {
      final composer = VerticalComposer(content, options, font);
      if (measurements != null) {
        composer.measurements = measurements;
        composer.measureKey = (
          await ContentFingerprint.of(content),
          options.chapterSignature,
          options.contentSize,
          options.publicationFonts.identity,
          ReadingFonts.environmentRevision,
        );
      }
      if (composer.formulas.isNotEmpty) {
        final work = sectionStyles != null && countFont == null
            ? composer.measurer.startPageMath(
                content,
                allowGroupedPrefix: fromStart,
              )
            : composer.measurer.prepareMath(content);
        if (work != null) await work;
      }
      return VerticalPaginator._(composer, countFont).._prepare(title);
    } catch (_) {
      if (countFont == null) {
        font?.close();
      } else {
        countFont.close();
      }
      rethrow;
    }
  }

  // 重定位若沿用同一份字体和样式，也要沿用同一次公式转换。
  bool get preparingFormulas => composer.measurer.pendingFormulaBlock != null;
  int _cursor = 0;
  bool complete = false;
  bool _closed = false;
  final int _fontRevision = ReadingFonts.environmentRevision;

  /// 上一段已经排完才可转交主字体。旧页只保留绘制结果，旧分页器此后不再关闭字体。
  VerticalFont? _fontForNextSection(LayoutOptions next) {
    final current = composer.options.settings;
    if (!complete ||
        _closed ||
        _tableWork != null ||
        _countFont != null ||
        _fontRevision != ReadingFonts.environmentRevision ||
        current.fontFamily != next.settings.fontFamily ||
        current.fontWeight != next.settings.fontWeight) {
      return null;
    }
    _closed = true;
    return composer.font;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_tableWork?.cancel());
    _tableWork = null;
    if (_countFont case final shared?) {
      shared.finishChapter();
    } else {
      composer.font?.close();
    }
  }

  final VerticalCountFont? _countFont;
  VerticalPaginator._(this.composer, this._countFont)
    : viewport = Size(
        math.max(1.0, composer.options.contentWidth),
        math.max(1.0, composer.options.contentHeight),
      ),
      authoredVertical = hasVerticalBody(composer.content);

  final VerticalComposer composer;
  final Size viewport;
  final bool authoredVertical;
  final pages = <PageSlice>[];
  int firstPage = 0;
  VerticalRestart? restart;
  int _startOffset = 0;
  bool get started => _cursor > 0 || _decorations != null || complete;
  final blocks = <MeasuredBlock>[];
  late final List<MeasuredBlock> frozenBlocks = List.unmodifiable(blocks);
  final _sideCaptions = <ContentTable, ({int index, bool before})>{};
  final _leadingCaptions = <ContentTable, List<int>>{};
  final _trailingCaptions = <ContentTable, List<int>>{};
  final _tableOffsets = <int, ContentTable>{};
  late final _imageChapter = composer.content.blocks.every(
    (b) => b.isContentless || b.kind == BlockKind.image,
  );

  final _imageCounts = <String, int>{};
  final _gallerySizing = GalleryImageSizing();
  final _cellBlocks = <String>{};
  final _headings = <String>{};
  VerticalTableView? _tableView;
  var _pieces = <VerticalPiece>[];
  var _repeated = <VerticalPiece>[];
  var _cells = <VerticalTableCellBox>[];
  var _fragments = <PageFragment>[];
  final _exclusions = <Rect>[];
  final _takenCaptions = <int>{};
  final _deferredTableCaptions = <int>{};
  final _captionStarts = <int, int>{};
  late double _right = viewport.width;
  double _portraitReserve = 0;
  var _band = 0;
  DisplayElement? _columnGroup;
  int _bandCount = 1;
  late double _bandRight = viewport.width;
  late double _bandLeft = viewport.width;
  int _pieceStart = 0, _fragmentStart = 0, _decorationStart = 0;
  bool _hadBands = false;
  double _bandGap = 0;
  PageAnchor? _start, _end;

  double get _bandHeight =>
      (viewport.height - (_bandCount - 1) * _bandGap) / _bandCount;

  VerticalFlow? _flow;
  VerticalMargin _previousMargin = const VerticalMargin.zero();
  final _legendBounds = <(int, int), Rect>{};
  final _inlineBounds = <(String, int, int), Rect>{};
  final _frames = <(int, int), VerticalFrame>{};
  final _rules = <Rect>[];
  final _locals = <VerticalFrame>[];
  final _drawnRules = <int>{};
  Size get _mediaSize => Size(
    math.max(
      1.0,
      viewport.width - (_flow?.leading ?? 0) - (_flow?.trailing ?? 0),
    ),
    _bandRect.height,
  );

  Rect get _bandRect => _flow?.content(_rawBand) ?? _rawBand;
  double get _available => math.max(1.0, _right - (_flow?.trailing ?? 0));

  void _begin(
    int index, {
    bool local = false,
    int? tableEnd,
    (int, int)? range,
  }) {
    final flow = VerticalFlow(
      composer,
      index,
      _rawBand.size,
      rotate: !authoredVertical,
      local: local,
      tableEnd: tableEnd,
      range: range,
    );
    final before = flow.beforeMargin;
    final extra =
        _previousMargin.extent +
        before.extent -
        _previousMargin.join(before).extent;
    if (_start != null &&
        _right + extra <
            math.max(
              flow.minWidth,
              flow.leading + flow.trailing + composer.fontSize,
            )) {
      _nextBand();
    } else if (_start != null) {
      _right += extra;
    }
    _previousMargin = const VerticalMargin.zero();
    _flow = flow;
    _right = math.min(viewport.width, flow.begin(_right));
  }

  final _containerStarts = <int, double>{};

  void _finish({bool more = false}) {
    final flow = _flow;
    if (flow == null) return;
    _right = flow.finish(
      _frames,
      _band,
      _rawBand,
      _right,
      starts: _containerStarts,
      more: more,
    );
    if (!more) {
      if (flow.placed) _previousMargin = flow.afterMargin;
      _flow = null;
    }
  }

  Rect get _rawBand => Rect.fromLTWH(
    0,
    _band * (_bandHeight + _bandGap),
    viewport.width,
    _bandHeight,
  );

  late final Set<String> _chapterStarts = spreadChapterStarts(
    composer.content,
    composer.options,
    composer.tree,
  );
  final _backgrounds = <int, VerticalBackgroundSpan>{};
  final _positionOrigins = <int, double>{};
  String? _title;
  int? _existingTitle;
  void _prepare(String title) {
    if (composer.options.insertChapterTitle && title.trim().isNotEmpty) {
      _existingTitle = ChapterLayout.chapterTitleBlockIndex(
        composer.content,
        title,
      );
      if (_existingTitle == null) _title = title;
    }
    _fitTitleSpacing();
    final source = composer.content.blocks;
    _prepareTableCaptions();
    for (final table in composer.content.tables) {
      final first = composer.tree.blockIndexById[table.blockIds.firstOrNull];
      if (first == null) continue;
      _tableOffsets[first] = table;
      _cellBlocks.addAll(table.blockIds);
    }
    for (final block in source) {
      if (block.kind == BlockKind.image && block.resourcePath != null) {
        _imageCounts.update(
          block.resourcePath!,
          (n) => n + 1,
          ifAbsent: () => 1,
        );
      }
      if (block.kind == BlockKind.heading) _headings.add(block.id);
      blocks.add(
        MeasuredBlock(
          blockId: block.id,
          kind: block.kind,
          text: block.runs.map((r) => r.text).join(),
          // 竖排绘制时才解析文字样式。点击链接也要拿到相同的上标信息，
          // 没有链接的段落直接复用原片段，避免为整章复制文字。
          runs: block.runs.any((run) => run.link != null && run.styleId != null)
              ? [
                  for (final run in block.runs)
                    if (run.link != null)
                      ResolvedRunStyle.of(run, composer.styles).applyTo(run)
                    else
                      run,
                ]
              : block.runs,
          resourcePath: block.resourcePath,
          height: 0,
          alt: block.alt,
          noteLink: block.noteLink,
        ),
      );
    }
  }

  Iterator<int>? _continuation;
  Iterator<int>? _decorations;

  // 一个原文位置可能挂有数百个装饰或整张空表。恢复时从上次的节点继续。
  bool _advanceRules(int index) {
    if (_decorations == null && composer.tree.emptyBefore(index).isEmpty) {
      return false;
    }
    final work = _decorations ??= _blockRules(index).iterator;
    if (work.moveNext()) return true;
    _decorations = null;
    return false;
  }

  // 容器末尾的装饰也要在收边前排完，跨页时先封住已经完成的部分。
  bool get _hasTail =>
      _flow?.placed == true &&
      composer.tree.emptyBefore(_cursor).isNotEmpty &&
      !composer.tree.flows.containsKey(_cursor - 1);

  Iterable<int> _closeSteps({bool standalone = false}) sync* {
    yield* _blockRules(_cursor, closing: true);
    _finish();
    if (standalone) _flush(tail: true);
  }

  void _finishBlock({bool standalone = false}) {
    if (_hasTail) {
      final work = _closeSteps(standalone: standalone).iterator;
      if (work.moveNext()) _continuation = work;
      return;
    }
    _finish();
    if (standalone) _flush(tail: true);
  }

  StreamIterator<void>? _tableWork;

  Future<void> step({bool keepSectionFont = false}) async {
    if (_tableWork case final work?) {
      if (!await work.moveNext()) _tableWork = null;
      return;
    }
    // 超长自然段保留迭代位置，翻页只接着排，避免把其余数百页一次性全部装入。
    if (_continuation != null) {
      if (!_continuation!.moveNext()) {
        _continuation = null;
        _finishBlock();
      }
      return;
    }
    if (composer.measurer.mathNeededAt(_cursor) case final work?) await work;
    final source = composer.content.blocks;
    if (_cursor >= source.length) {
      if (_advanceRules(_cursor)) return;
      if (_start == null && pages.isEmpty && !_hasSealed) {
        final id = backgroundOnlyPageAnchor(composer.content);
        if (id != null) _start = _end = PageAnchor(blockId: id, utf16Offset: 0);
      }
      _flush(tail: true);
      complete = true;
      if (keepSectionFont && _countFont == null) {
        composer.font?.clearChapter();
      } else {
        close();
      }
      return;
    }
    final index = _cursor;
    final block = source[index];
    // 只有尚未越过的图注需要抑制重复布局。越过后允许正文重新保存断点。
    // 与横排一样，首格只负责启动整表。它自己不可见时仍须排后面的行。
    final table = _tableOffsets[index];
    if (_deferredTableCaptions.contains(index) ||
        _takenCaptions.remove(index) ||
        table == null && composer.tree.hiddenBlocks.contains(index)) {
      _cursor++;
      return;
    }
    if (_decorations == null &&
        _start != null &&
        (_chapterStarts.contains(block.id) ||
            composer.tree.pageBreaks[block.id]?.contains(0) == true)) {
      _flush(tail: true);
    }
    if (_advanceRules(index)) return;
    _cursor++;
    if (table != null) {
      _setColumns(null);
      // 长表分批准备单元格，并在每个分页处交回控制权。
      final work = _tableWork = StreamIterator(_tableSteps(table));
      if (!await work.moveNext()) _tableWork = null;
      return;
    }
    if (_cellBlocks.contains(block.id)) return;
    final chain = composer.tree.source?.chainOfBlock(index) ?? const [];
    _setColumns(
      chain.reversed.where((e) => (e.columnCount ?? 1) > 1).firstOrNull,
    );
    final size = index == _existingTitle
        ? composer.fontSize + 4
        : composer.sizeOf(block);
    if (_title != null) _insertTitle(block);
    if (_absolute(index, size, chain)) return;
    if (block.kind == BlockKind.divider) {
      _divider(block, index, size);
      return;
    }
    if (block.kind == BlockKind.heading || block.kind == BlockKind.image) {
      await _keepOpening(index);
    }
    _exclusions.removeWhere((r) => r.left >= _right);
    if (_exclusions.isNotEmpty) {
      final clear = composer
          .styles?[composer.tree.authorStyleIdFor(index) ?? block.styleId ?? 0]
          .block
          .clear;
      _clearFloats(clear);
    }
    if (!authoredVertical &&
        !block.isContentless &&
        block.kind != BlockKind.image &&
        await _floatText(index, chain, size)) {
      return;
    }
    if (composer.tree.portraits[block.id]?.name.id == block.id) {
      await _reservePortrait(index);
    }
    if (block.kind == BlockKind.image && block.resourcePath != null) {
      if (_placeOverlay(index, size)) return;
      _begin(index);
      await _placeImage(index, block, size);
      if (_continuation == null) _finishBlock();
    } else if (!block.isContentless) {
      if (_titleCandidate(index) && await _titlePlate(index)) return;
      if (_localHorizontal(index)) {
        _begin(index, local: true);
        final lines = _horizontal(index, size).iterator;
        if (lines.moveNext()) {
          _continuation = lines;
        } else {
          _finishBlock();
        }
      } else {
        if (composer.tree.inlineLayoutCandidates.containsKey(index) &&
            await _placeInlineRow(index, size)) {
          return;
        }
        if (composer.tree.flows.containsKey(index) ||
            composer.tree.pageBreaks[block.id]?.any((o) => o > 0) == true) {
          final parts = _sections(
            index,
            await _withImages(index, size, wrap: true),
            size,
          ).iterator;
          if (parts.moveNext()) _continuation = parts;
          return;
        }
        _begin(index);
        await _placeText(index, size);
        if (_continuation == null) _finishBlock();
      }
    }
  }

  bool _hasSealed = false;
  // 仅独立计页任务使用。断页规则相同，计数时不再创建绘制数据。
  void Function()? onPageSealed;
  void _flush({bool tail = false, double? nextEdge}) {
    final start = _start, end = _end;
    if (start != null && end != null) {
      if (_bandCount > 1) _finishBands(tail, nextEdge);
      _hasSealed = true;
      if (onPageSealed case final count?) {
        firstPage++;
        count();
      } else {
        final notches = <int, Rect>{};
        // 框题占据起始边。移到首列文字中心，只让出标题实际使用的那段边线。
        if (_legendBounds.isNotEmpty) {
          for (final (i, entry) in _frames.entries.indexed) {
            final f = entry.value, title = _legendBounds[entry.key];
            if (title == null || !f.right || title.center.dx <= f.rect.left) {
              continue;
            }
            _frames[entry.key] = (
              rect: Rect.fromLTRB(
                f.rect.left,
                f.rect.top,
                title.center.dx,
                f.rect.bottom,
              ),
              top: f.top,
              left: f.left,
              right: f.right,
              bottom: f.bottom,
              box: f.box,
            );
            notches[i] = title.inflate(2);
          }
        }
        pages.add(
          PageSlice(
            index: firstPage + pages.length,
            fragments: _fragments,
            usedHeight: viewport.height,
            start: start,
            end: end,
            vertical: VerticalPage(
              _pieces,
              backgrounds: _sliceBackgrounds(tail),
              legendGaps: notches,
              advance:
                  viewport.width -
                  (_bandCount > 1 ? _right : nextEdge ?? _right),
              imageLeft: _pieces.isEmpty
                  ? null
                  : _fragments
                        .map((f) => f.imagePlacement?.left)
                        .whereType<double>()
                        .fold<double>(viewport.width, math.min),
              frames: [
                for (final frame in _frames.values)
                  tail ? frame : continueVerticalFrame(frame),
                ..._locals,
                ...verticalInlineFrames(composer, _pieces, _inlineBounds),
                if (_repeated.isNotEmpty)
                  ...verticalInlineFrames(composer, _repeated, _inlineBounds),
              ],
              cells: _cells,
              tableView: _tableView,
              repeated: _repeated,
              rules: [..._rules],
            ),
          ),
        );
      }
    }
    _previousMargin = const VerticalMargin.zero();
    _positionOrigins.clear();
    _legendBounds.clear();
    _frames.clear();
    _inlineBounds.clear();
    _containerStarts.clear();
    _locals.clear();
    _rules.clear();
    _tableView = null;
    _pieces = [];
    _repeated = [];
    _cells = [];
    _fragments = [];
    _exclusions.clear();
    _start = _end = null;
    _right = viewport.width;
    _hadBands = false;
    _resetBands();
  }

  void _appendPiece(VerticalPiece piece, {bool repeat = false}) {
    _flow?.placed = true;
    final ink = piece.ink;
    final scale = ink is VerticalScaledInk ? ink.scale : 1.0;
    final inner = ink is VerticalScaledInk ? ink.inner : ink;
    if (inner case final _InlineBoxInk inline) {
      final base = Offset(
        piece.rect.center.dx - inline.width * scale / 2,
        piece.rect.top,
      );
      // 正文占位含外距。装饰从实际框开始，左右内边距由 verticalInlineFrames 补上。
      _inlineBounds[(piece.blockId, piece.start, piece.end)] =
          (base + inline.content.topLeft * scale) &
          (inline.content.size * scale);
      for (final p in inline.children) {
        _appendPiece((
          blockId: p.blockId,
          start: p.start,
          end: p.end,
          ink: scale == 1 || p.ink is VerticalMediaInk
              ? p.ink
              : VerticalScaledInk(p.ink, scale),
          rect: (base + p.rect.topLeft * scale) & (p.rect.size * scale),
          gapBefore: p.gapBefore * scale,
        ), repeat: repeat);
      }
      return;
    }
    if (repeat) {
      _repeated.add(piece);
      return;
    }
    if (piece.ink case final VerticalMediaInk image) {
      final size = image.figure.size;
      final scale = math.min(
        1.0,
        math.min(
          piece.rect.width / size.width,
          piece.rect.height / size.height,
        ),
      );
      _addImage(
        image.figure.block,
        image.figure.contentIn(
          Rect.fromCenter(
            center: piece.rect.center,
            width: size.width * scale,
            height: size.height * scale,
          ),
        ),
      );
      // 公式占用一段原文，必须保留命中、高亮与搜索范围。
      if (piece.end > piece.start) _pieces.add(piece);
      _start ??= PageAnchor(
        blockId: piece.blockId,
        utf16Offset: piece.start,
        affinity: LocatorAffinity.before,
      );
      _end = PageAnchor(
        blockId: piece.blockId,
        utf16Offset: piece.end,
        affinity: LocatorAffinity.after,
      );
      return;
    }
    _pieces.add(piece);
    _start ??= PageAnchor(blockId: piece.blockId, utf16Offset: piece.start);
    _end = PageAnchor(blockId: piece.blockId, utf16Offset: piece.end);
  }

  // 有些书在 body 统一指定靠左。这样的正文仍用阅读器的两端对齐，
  // 只有区别于整章默认值的局部对齐才保留。每章只查一次。
  late final bool _bodyAlignsLeft =
      composer.tree.source?.elements.any(
        (element) =>
            element.tag == 'body' &&
            composer.styles?[element.styleId ?? 0].block.textAlign?.name ==
                'left',
      ) ??
      false;

  // 正文沿用横排对段落类型和书内指定对齐的判断。竖排标题仅做禁排，不拉长。
  bool _justifies(int index) {
    final block = composer.content.blocks[index];
    if (block.kind == BlockKind.heading || block.kind == BlockKind.codeBlock) {
      return false;
    }
    final styleId = composer.tree.authorStyleIdFor(index) ?? block.styleId;
    final style = composer.styles?[styleId ?? 0];
    final align = resolveBookAlignment(
      style?.block.textAlign?.name,
      style?.table.direction == 'rtl',
    );
    final localAlign = align == 'left' && _bodyAlignsLeft ? null : align;
    return composer.options.justifies(block.kind, localAlign);
  }
}

extension on List<ContentBlock> {
  ContentBlock? elementAtOrNull(int index) =>
      index < length ? this[index] : null;
}
