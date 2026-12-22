import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/models/book_document.dart';
import '../../../domain/models/display_source_index.dart';
import '../../styles/chapter_styler.dart';
import '../../styles/style_table.dart';
import '../../styles/style_box_value.dart' show TextDecorationLine;
import '../display_tree.dart';
import '../block_measure.dart';
import '../block_measurement_cache.dart';
import '../run_style_resolver.dart';
import '../measured_block.dart';
import '../resolve_block_box.dart';
import '../../styles/style_value.dart';
import '../layout_options.dart';
import '../ruby_source.dart';
import 'vertical_annotations.dart';
import 'vertical_code.dart';
import 'vertical_book_box.dart';
import 'writing_direction.dart';
import 'vertical_font.dart';
import 'vertical_page.dart';
import 'vertical_wrapping.dart';
import 'vertical_typesetting.dart';

final _punctuation = RegExp(r'^[\p{P}\p{S}]+$', unicode: true);

class VerticalComposer {
  VerticalComposer(this.content, this.options, this.font)
    : tree = DisplayTree.build(content),
      styles = ChapterStyler.layoutTableOf(content) {
    for (final element in tree.source?.elements ?? const <DisplayElement>[]) {
      if (element.tag == 'ruby' && element.rubyPosition != null) {
        for (final range in element.ranges) {
          (rubyPositions[range.block] ??= []).add((
            range: range,
            side: element.rubyPosition!,
          ));
        }
      }
      final paint = styles?[element.styleId ?? 0].text;
      if (paint?.emphasis != null ||
          paint?.decoration?.lines.isNotEmpty == true) {
        for (final range in element.ranges) {
          (decorationSpans[range.block] ??= []).add((
            range: range,
            style: element.styleId!,
          ));
        }
      }
      if (element.textOrientation == null &&
          element.textCombine == null &&
          element.language == null &&
          !element.ownWritingMode) {
        continue;
      }
      for (final index in element.ranges.map((r) => r.block).toSet()) {
        (hints[index] ??= []).add(element);
      }
    }
  }

  // 仅在窄屏的短题页压缩列间装饰留白，文字、框线和图像保持各自的尺寸。
  double titleSpaceScale = 1;
  // 同一列表只测量一次编号，换位数时正文起点不变。
  late final _markerWidths = _measureMarkers();
  Object? _list(int i) =>
      tree.chains[i].where((c) => c.role == 'list').lastOrNull?.elementId;
  Map<Object?, double> _measureMarkers() {
    final result = <Object?, double>{};
    for (final (i, b) in content.blocks.indexed) {
      if (b.kind != BlockKind.listItem) continue;
      final marker = measurer.markerForLayout(b);
      if (marker == null) continue;
      final key = _list(i);
      final w = VerticalTextInk(marker, style(fontSize * .85)).width;
      result[key] = math.max(result[key] ?? fontSize, w + fontSize * .16);
    }
    return result;
  }

  double markerExtent(int index, double size) =>
      size * (_markerWidths[_list(index)] ?? fontSize) / fontSize;
  final ChapterContent content;
  final LayoutOptions options;
  late final measurer = BlockMeasurer(
    options,
    displayTree: tree,
    styleTable: styles,
  );
  final VerticalFont? font;
  final DisplayTree tree;
  late final captionIds = tree.galleryCaptions.values.map((b) => b.id).toSet();
  final StyleTable? styles;
  final hints = <int, List<DisplayElement>>{};
  // 密集注音章节按块索引，避免每个母字重新扫描整章的元素树。
  final rubyPositions = <int, List<({DisplayTextRange range, String side})>>{};
  Map<int, List<DisplayElement>> get formulas => tree.formulaElementsByBlock;
  final decorationSpans = <int, List<({DisplayTextRange range, int style})>>{};

  late final _cells = {for (final t in content.tables) ...t.blockIds};
  double get fontSize =>
      options.textScaler.scale(options.settings.fontSize.toDouble());

  double sizeOf(ContentBlock block) {
    if (block.kind != BlockKind.heading) return fontSize;
    // 与横排使用同一套标题层级和原书相对字号。副标题仍按各自的 run 排。
    final first = block.runs.firstOrNull;
    final px = first == null
        ? null
        : measurer
              .runForLayout(block, first, tableCell: _cells.contains(block.id))
              .style
              .fontSize;
    return options.textScaler.scale(
      px ?? options.settings.fontSize + headingSizeDelta(block.level),
    );
  }

  late final _rotateInline = !hasVerticalBody(content);

  TextStyle style(double size) => TextStyle(
    fontFamily: options.settings.fontFamily,
    fontSize: size,
    fontWeight: options.settings.fontWeight >= 700
        ? FontWeight.bold
        : FontWeight.normal,
  );

  final _inlineBoxes = <InlineBoxSpan, BlockBox?>{};
  BlockBox? inlineBox(InlineBoxSpan span) => _inlineBoxes.putIfAbsent(span, () {
    BlockBox? orient(BlockBox? box) =>
        _rotateInline && box != null ? rotateBookBox(box) : box;
    final style = styles?[span.styleId ?? 0];
    if (style == null || span.styleId == null) {
      return orient(BlockBox.fromRaw(span.box, fontSize));
    }
    final px =
        style.text.fontSize?.resolve(
          parentFontSize: fontSize,
          rootFontSize: fontSize,
        ) ??
        fontSize * span.scale;
    return orient(
      resolveBlockBox(
        style.box,
        LengthContext(
          fontSize: px,
          rootFontSize: fontSize,
          reference: options.contentHeight,
        ),
      ),
    );
  });

  VerticalUnit _pad(ContentBlock block, VerticalUnit unit) {
    var before = 0.0, after = 0.0, side = 0.0;
    for (final span in block.inlineBoxes) {
      if (span.start >= unit.end || span.end <= unit.start) continue;
      final box = inlineBox(span);
      if (box == null) continue;
      // 角标的边框随整页转向。原左右内边距沿列方向保留，
      // 上下边线在字格内部绘制，不能把角标整体从外框推开。
      final corner = tree.frameLabels.contains(tree.blockIndexById[block.id]);
      if (unit.start == span.start && span.first) {
        before += box.insetTop;
      }
      if (unit.end == span.end && span.last) {
        after += box.insetBottom;
      }
      if (!corner) side += math.max(box.insetLeft, box.insetRight);
    }
    if (before + after + side == 0) return unit;
    return (
      text: unit.text,
      start: unit.start,
      end: unit.end,
      language: unit.language,
      advance: unit.advance + before + after,
      ink: VerticalPaddingInk(unit.ink, before, after, side / fontSize),
    );
  }

  // 只按真实的样式边界切分，普通正文仍一次交给 HarfBuzz。每段保留原文偏移，
  // 行内代码底色、着重号等可以在自动换列后按各自的可见范围重新绘制。
  List<VerticalUnit> _shapeRange(
    int index,
    String text,
    int start,
    int end,
    double extent,
    double? codeHeight, {
    bool annotation = false,
  }) {
    if (start >= end) return const [];
    final block = content.blocks[index];
    final language =
        tree.source?.ownerOfBlock(index)?.language ??
        styles?[block.styleId ?? 0].text.language;
    final units = <VerticalUnit>[];
    var offset = 0;
    for (final run in block.runs) {
      final lo = math.max(start, offset);
      offset += run.text.length;
      final hi = math.min(end, offset);
      if (lo >= hi) continue;
      final resolved = measurer.runForLayout(
        block,
        run,
        tableCell: _cells.contains(block.id),
      );
      final face = codeHeight == null
          ? resolved.style
          : verticalCodeStyle(resolved.style);
      final source = resolved.run;
      // 注音和上下标由各自的布局单元缩放，不能重复套用它们的比例。
      final nested = tree.flows.containsKey(index);
      final useCellStyle =
          extent != fontSize &&
          _cells.contains(block.id) &&
          styles?[run.styleId ?? block.styleId ?? 0].text.fontSize != null;
      final sameSize =
          annotation ||
          source.isScript ||
          (extent != fontSize &&
              block.kind != BlockKind.heading &&
              !nested &&
              !useCellStyle);
      final px = sameSize
          ? extent
          : options.textScaler.scale(face.fontSize ?? extent);
      final family = face.fontFamily;
      final fromBook =
          options.settings.useBookFontsInSimplified &&
          family != null &&
          family != options.settings.fontFamily &&
          options.publicationFonts.identity.isNotEmpty;
      final bytes = fromBook ? options.publicationFonts.sources[family] : null;
      final verticalFace = bytes == null
          ? null
          : font?.publication(family!, bytes, face.fontWeight?.value ?? 400);
      final glyphStyle = TextStyle(
        fontFamily: face.fontFamily,
        fontFamilyFallback: face.fontFamilyFallback,
        fontSize: px,
        fontStyle: face.fontStyle,
        fontWeight: face.fontWeight,
        locale: face.locale,
      );
      final part = verticalUnits(
        text.substring(lo, hi),
        glyphStyle,
        fromBook ? verticalFace : font,
        hints[index] ?? const [],
        index,
        codeHeight: codeHeight,
        sourceOffset: lo,
        paragraph: text,
        defaultLanguage: language,
      );
      final shadows = measurer.shadowsForLayout(block, run);
      final bold = source.bold && options.settings.fontWeight < 600;
      final color = face.color;
      final spacing = face.letterSpacing ?? 0;
      final word = face.wordSpacing ?? 0;
      if (shadows == null &&
          !bold &&
          !source.italic &&
          !source.strike &&
          color == null &&
          source.link == null &&
          spacing == 0 &&
          word == 0 &&
          px == extent &&
          block.inlineBoxes.isEmpty) {
        units.addAll(part);
      } else {
        for (final unit in part) {
          final ink = VerticalStyleInk(
            unit.ink,
            size: px,
            bold: bold,
            shadows: shadows,
            italic: source.italic,
            strike: source.strike,
            foreground: color,
            link: source.link != null,
          );
          final extra = spacing + (unit.text == ' ' ? word : 0);
          units.add((
            text: unit.text,
            language: unit.language,
            start: unit.start,
            end: unit.end,
            advance: math.max(0.0, unit.advance + extra),
            ink: ink,
          ));
        }
      }
      if (hi == end) break;
    }
    return units;
  }

  VerticalMeasurements? measurements;
  Object? measureKey;

  List<VerticalUnit> units(
    int index,
    double size, {
    double? availableHeight,
    bool table = false,
  }) {
    final cache = measurements;
    if (cache == null) return _shapeBlock(index, size, availableHeight);
    final key = (measureKey, index, size, availableHeight, table);
    final saved = cache.get(key);
    // 断词和行内盒子会改动列表，不能把这些局部修改带到下次测量。
    if (saved != null) return List.of(saved);
    final result = _shapeBlock(index, size, availableHeight);
    if (font?.needsFallback != true) cache.put(key, List.unmodifiable(result));
    return result;
  }

  List<VerticalUnit> _shapeBlock(
    int index,
    double size,
    double? availableHeight,
  ) {
    final block = content.blocks[index];
    var text = block.runs.length == 1
        ? block.runs.single.text
        : block.runs.map((r) => r.text).join();
    if (block.breaks.isNotEmpty) {
      final codes = text.codeUnits.toList();
      for (final offset in block.breaks) {
        if (offset >= 0 && offset < codes.length) codes[offset] = 10;
      }
      text = String.fromCharCodes(codes);
    }
    final code = block.kind == BlockKind.codeBlock;
    final limit = code ? availableHeight ?? options.contentHeight : null;
    final soft = tree.softBreaks[index];
    List<VerticalUnit> shape(int start, int end, double extent) {
      if (soft == null || code) {
        return _shapeRange(index, text, start, end, extent, limit);
      }
      final parts = <VerticalUnit>[];
      for (final cut
          in (soft.where((p) => p > start && p < end).toList()..sort())) {
        parts.addAll(_shapeRange(index, text, start, cut, extent, limit));
        start = cut;
      }
      parts.addAll(_shapeRange(index, text, start, end, extent, limit));
      return parts;
    }

    List<VerticalUnit> finish(List<VerticalUnit> units) {
      if (units.isEmpty) return units;
      if (!code) {
        var offset = 0, cursor = 0;
        final white =
            styles?[tree.authorStyleIdFor(index) ?? block.styleId ?? 0]
                .text
                .whiteSpace;
        int? start;
        for (final run in block.runs) {
          final nowrap =
              (styles?[run.styleId ?? 0].text.whiteSpace ?? white)?.name ==
              'nowrap';
          if (!nowrap && start != null) {
            bindVerticalRun(
              units,
              start,
              cursor,
              availableHeight ?? options.contentHeight,
            );
            start = null;
          }
          offset += run.text.length;
          while (cursor < units.length && units[cursor].start < offset) {
            if (nowrap) {
              if (units[cursor].text == '\n') {
                if (start != null) {
                  bindVerticalRun(
                    units,
                    start,
                    cursor,
                    availableHeight ?? options.contentHeight,
                  );
                }
                start = null;
              } else {
                start ??= cursor;
              }
            }
            cursor++;
          }
        }
        if (start != null) {
          bindVerticalRun(
            units,
            start,
            cursor,
            availableHeight ?? options.contentHeight,
          );
        }
        return units;
      }
      final face = measurer.runForLayout(block, block.runs.first).style;
      return verticalCodeUnits(
        units: units,
        text: text,
        block: block,
        index: index,
        source: tree.source,
        space: measurer.codeSpaceWidth(verticalCodeStyle(face)),
      );
    }

    final result = <VerticalUnit>[];
    var start = 0;
    for (final ruby in RubySource.of(tree.source, index)) {
      if (ruby.start < start || ruby.end > text.length) continue;
      result.addAll(shape(start, ruby.start, size));
      final base = shape(ruby.start, ruby.baseEnd, size);
      var offset = 0;
      final run = block.runs
          .where((r) => (offset += r.text.length) > ruby.labelStart)
          .firstOrNull;
      final requested = styles?[run?.styleId ?? 0].text.fontSize?.resolve(
        parentFontSize: fontSize,
        rootFontSize: fontSize,
      );
      final ratio = requested == null || requested >= size
          ? .46
          : (requested / size).clamp(.25, .65);
      final label = _shapeRange(
        index,
        text,
        ruby.labelStart,
        ruby.labelEnd,
        size * ratio,
        limit,
        annotation: true,
      );
      double advance(List<VerticalUnit> units) =>
          units.fold(0.0, (a, u) => a + u.advance);
      final position = rubyPositions[index]
          ?.where(
            (entry) =>
                entry.range.start <= ruby.start && entry.range.end > ruby.start,
          )
          .lastOrNull
          ?.side;
      result.add((
        text: text.substring(ruby.start, ruby.baseEnd),
        language: base.firstOrNull?.language ?? "zh-CN",
        start: ruby.start,
        end: ruby.end,
        advance: math.max(advance(base), advance(label)),
        ink: VerticalRubyInk(base, label, position == 'under', ratio),
      ));
      start = ruby.end;
    }
    result.addAll(shape(start, text.length, size));
    if (block.inlineBoxes.isNotEmpty) {
      for (var i = 0; i < result.length; i++) {
        result[i] = _pad(block, result[i]);
      }
    }
    final hidden = [
      ...?tree.hiddenText[index],
      for (final at in tree.hiddenBreaks[index] ?? const <int>{}) (at, at + 1),
    ];
    // 常见的无装饰段落无需逐字扫描样式、正则识别标点再复制一份列表。
    if (hidden.isEmpty &&
        !decorationSpans.containsKey(index) &&
        block.runs.every((run) {
          final paint = styles?[run.styleId ?? block.styleId ?? 0].text;
          return paint?.verticalAlign == null &&
              !run.underline &&
              !run.isScript &&
              paint?.emphasis == null &&
              paint?.decoration?.lines.isNotEmpty != true;
        })) {
      return finish(result);
    }
    var run = 0, runTop = 0;
    TextRun? cached;
    final decorated = <VerticalUnit>[];
    for (final unit in result) {
      while (run + 1 < block.runs.length &&
          unit.start >= runTop + block.runs[run].text.length) {
        runTop += block.runs[run++].text.length;
        cached = null;
      }
      if (hidden.any(
        (range) => unit.start >= range.$1 && unit.end <= range.$2,
      )) {
        continue;
      }
      final source = cached ??= ResolvedRunStyle.of(
        block.runs[run],
        styles,
      ).applyTo(block.runs[run]);
      final span = decorationSpans[index]
          ?.where(
            (span) =>
                span.range.start <= unit.start && unit.start < span.range.end,
          )
          .lastOrNull;
      final runStyle = styles?[source.styleId ?? block.styleId ?? 0].text;
      final textStyle = span == null ? runStyle : styles?[span.style].text;
      final emphasis =
          unit.text.trim().isEmpty || _punctuation.hasMatch(unit.text)
          ? null
          : textStyle?.emphasis;
      final underline =
          source.underline ||
          textStyle?.decoration?.lines.contains(TextDecorationLine.underline) ==
              true;
      final deco = textStyle?.decoration;
      final overline =
          deco?.lines.contains(TextDecorationLine.overline) == true;
      if (emphasis == null && !underline && !overline && !source.isScript) {
        decorated.add(unit);
        continue;
      }
      final color = textStyle?.emphasisColor?.argb;
      decorated.add((
        text: unit.text,
        language: unit.language,
        start: unit.start,
        end: unit.end,
        advance: source.isScript ? unit.advance * kScriptScale : unit.advance,
        ink: VerticalDecoratedInk(
          source.isScript
              ? VerticalScriptInk(unit.ink, source.superscript)
              : unit.ink,
          emphasis,
          underline,
          emphasis == null ||
              textStyle?.emphasisPosition?.contains('left') == true,
          color == null ? null : Color(color),
          pattern: deco?.style,
          overline: overline,
          stroke: deco?.thickness?.isAuto == false
              ? deco!.thickness!.resolve(
                  LengthContext(
                    fontSize: size,
                    rootFontSize: fontSize,
                    reference: size,
                  ),
                )
              : null,
          lineColor: deco?.color == null ? null : Color(deco!.color!.argb),
        ),
      ));
    }
    return finish(decorated);
  }
}
