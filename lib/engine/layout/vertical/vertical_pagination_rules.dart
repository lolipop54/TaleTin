part of 'vertical_paginator.dart';

extension _VerticalPaginationRules on VerticalPaginator {
  Map<int, VerticalBackgroundSlice> _sliceBackgrounds(bool tail) {
    final slices = <int, VerticalBackgroundSlice>{};
    for (final (index, entry) in _frames.entries.indexed) {
      final f = tail ? entry.value : continueVerticalFrame(entry.value);
      if (f.box.cloneDecoration || f.box.backgroundImage == null) continue;
      final id = entry.key.$2;
      final span = _backgrounds.putIfAbsent(id, VerticalBackgroundSpan.new);
      slices[index] = (span: span, before: span.width);
      span.width += f.rect.width;
      if (f.left) _backgrounds.remove(id);
    }
    return slices;
  }

  Offset _absoluteOrigin(
    ComputedStyle style,
    Rect area,
    Size size,
    bool native,
  ) {
    final inline = native ? area.width : area.height;
    final cross = native ? area.height : area.width;
    double pos(bool y, double extent) =>
        DisplayPosition.offset(
          style,
          composer.options,
          inline,
          cross,
          extent,
          vertical: y,
        ) ??
        0;
    final left = native
        ? area.left + pos(false, size.width)
        : area.right - pos(true, size.width) - size.width;
    final top = area.top + pos(native, size.height);
    return Offset(
      left.clamp(area.left, math.max(area.left, area.right - size.width)),
      top.clamp(area.top, math.max(area.top, area.bottom - size.height)),
    );
  }

  // 绝对定位脱离正文。先在原书的包含块里求距离，再转成纸面坐标。
  bool _absolute(int index, double em, List<DisplayElement> chain) {
    final styles = composer.styles;
    if (styles == null || chain.isEmpty) return false;
    final node = chain.reversed
        .where(
          (e) => styles[e.styleId ?? 0].block.position == PositionSpec.absolute,
        )
        .firstOrNull;
    for (final parent in chain) {
      if (parent == node) break;
      final pos = styles[parent.styleId ?? 0].block.position;
      if (pos != null && pos != PositionSpec.static) {
        _positionOrigins.putIfAbsent(parent.id, () => _right);
      }
    }
    if (node == null || node.firstBlock != index || node.lastBlock == null) {
      return false;
    }
    final style = styles[node.styleId ?? 0];
    if (style.block.inset == null) return false;
    final parent = chain.reversed
        .where((e) => _positionOrigins.containsKey(e.id))
        .firstOrNull;
    var area = _rawBand;
    if (parent != null) {
      final flow = VerticalFlow(
        composer,
        index,
        area.size,
        rotate: !authoredVertical,
        local: false,
        stopAt: parent.id,
      );
      area = flow.content(area);
      final edge = _positionOrigins[parent.id]! - flow.leading;
      final extent = styles[parent.styleId ?? 0].size.height;
      final w = extent == null || extent.isAuto
          ? edge
          : extent.resolve(
              LengthContext(
                fontSize: em,
                rootFontSize: composer.fontSize,
                reference: area.width,
              ),
            );
      area = Rect.fromLTRB(math.max(0, edge - w), area.top, edge, area.bottom);
    }
    if (area.isEmpty) return false;
    Offset origin(Size size) =>
        _absoluteOrigin(style, area, size, authoredVertical);

    // 整组试排成功以后才占用原文块。容器放不下时保留正常分页，避免漏图漏字。
    if (node.lastBlock == index &&
        composer.content.blocks[index].kind == BlockKind.divider) {
      _divider(
        composer.content.blocks[index],
        index,
        em,
        locate: origin,
        parent: area,
      );
      return true;
    }
    final draw = <void Function(Offset)>[];
    var width = 0.0, height = 0.0;
    for (var i = index; i <= node.lastBlock!; i++) {
      final at = i;
      if (composer.tree.hiddenBlocks.contains(at)) continue;
      final block = composer.content.blocks[at];
      if (_cellBlocks.contains(block.id) || block.inlineImages.isNotEmpty) {
        return false;
      }
      final px = at == index ? em : composer.sizeOf(block);
      if (block.kind == BlockKind.image && block.resourcePath != null) {
        final img = verticalFigure(
          block: block,
          sourceIndex: at,
          tree: composer.tree,
          styles: styles,
          viewport: area.size,
          fontSize: px,
          authoredVertical: authoredVertical,
          standalone: false,
          allowDecoration: false,
        );
        width += img.size.width;
        height = math.max(height, img.size.height);
        final offset = width;
        draw.add((origin) {
          _addImage(img.block, origin.translate(-offset, 0) & img.size);
          _start ??= PageAnchor(
            blockId: block.id,
            utf16Offset: 0,
            affinity: LocatorAffinity.before,
          );
          _end = PageAnchor(
            blockId: block.id,
            utf16Offset: 0,
            affinity: LocatorAffinity.after,
          );
        });
      } else {
        if (block.runLength == 0) return false;
        final units = composer.units(at, px);
        final strings = [for (final u in units) u.text];
        final edge = width;
        final fits = <VerticalColumnFit>[];
        for (var first = 0; first < units.length;) {
          final fit = fitVerticalColumn(
            units,
            strings,
            first,
            area.height,
            justify: false,
          );
          height = math.max(
            height,
            units
                .getRange(first, fit.visibleEnd)
                .fold<double>(0, (a, b) => a + b.advance),
          );
          fits.add(fit);
          first = fit.next;
        }
        if (fits.isEmpty) return false;
        width += px * fits.length;
        draw.add((origin) {
          _fragments.add(PageFragment.whole(blocks[at], y: origin.dy));
          for (final (col, fit) in fits.indexed) {
            final rect = Rect.fromLTWH(
              origin.dx - edge - (col + 1) * px,
              origin.dy,
              px,
              math.min(area.height, height),
            );
            for (final p in verticalColumnPieces(
              block.id,
              units,
              rect,
              fit: fit,
            )) {
              _appendPiece(p);
            }
          }
        });
      }
      if (width > area.width) return false;
    }
    if (draw.isEmpty) return false;
    final size = Size(width, math.min(area.height, height));
    final pos = origin(size);
    final box = resolveBlockBox(
      style.box,
      LengthContext(
        fontSize: em,
        rootFontSize: composer.fontSize,
        reference: authoredVertical ? area.width : area.height,
      ),
    );
    if (box != null) {
      _locals.add((
        rect: pos & size,
        box: authoredVertical ? box : rotateBookBox(box),
        top: true,
        bottom: true,
        left: true,
        right: true,
      ));
    }
    for (final place in draw) {
      place(pos.translate(size.width, 0));
    }
    _cursor = node.lastBlock! + 1;
    return true;
  }

  // 合成标题不改变原文偏移，也不混入复制和搜索。
  void _insertTitle(ContentBlock anchor) {
    final title = _title!;
    _title = null;
    final em = composer.fontSize + 4;
    final units = verticalUnits(
      title,
      composer.style(em),
      composer.font,
      const [],
      0,
    );
    final strings = [for (final u in units) u.text];
    for (var n = 0; n < units.length && _right >= 2 * em;) {
      final fit = fitVerticalColumn(
        units,
        strings,
        n,
        _bandRect.height,
        justify: false,
      );
      final used = units
          .getRange(n, fit.visibleEnd)
          .fold<double>(0, (a, b) => a + b.advance);
      final col = Rect.fromLTWH(
        _right - em,
        _bandRect.top + math.max(0, (_bandRect.height - used) / 2),
        em,
        used,
      );
      for (final piece in verticalColumnPieces(
        anchor.id,
        units,
        col,
        fit: fit,
      )) {
        _repeated.add((
          blockId: anchor.id,
          start: 0,
          end: 0,
          rect: piece.rect,
          ink: piece.ink,
          gapBefore: 0,
        ));
      }
      _right -= em * 1.35;
      n = fit.next;
    }
    _right -= math.min(em, math.max(0.0, _right - em));
  }

  Future<void> _keepOpening(int index) async {
    if (_start == null || _bandCount != 1) return;
    final list = composer.content.blocks;
    var at = index;
    double need = 0;
    if (list[at].kind == BlockKind.image) {
      if (list.elementAtOrNull(at + 1)?.kind != BlockKind.heading) return;
      final img = verticalFigure(
        block: list[at],
        sourceIndex: at,
        tree: composer.tree,
        styles: composer.styles,
        viewport: _mediaSize,
        fontSize: composer.fontSize,
        authoredVertical: authoredVertical,
        standalone: false,
        containerWidth: composer.measurer.imageContainerWidth(list[at]),
        allowDecoration: false,
      );
      need += img.size.width + composer.fontSize * .32;
      at++;
    }
    while (at < list.length &&
        list[at].kind == BlockKind.heading &&
        need < viewport.width) {
      final h = list[at];
      if (at > index && composer.tree.pageBreaks[h.id]?.contains(0) == true) {
        break;
      }
      final em = composer.sizeOf(h);
      final units = composer.units(at, em);
      final strings = [for (final u in units) u.text];
      for (var n = 0; n < units.length;) {
        n = fitVerticalColumn(
          units,
          strings,
          n,
          _bandHeight,
          justify: false,
        ).next;
        need += em * composer.options.settings.lineHeight;
      }
      need += em * composer.options.settings.paragraphGapEm;
      at++;
    }
    if (at < list.length &&
        composer.tree.pageBreaks[list[at].id]?.contains(0) != true) {
      final next = list[at];
      final pitch = composer.fontSize * composer.options.settings.lineHeight;
      var reserve = pitch;
      if (next.kind == BlockKind.image &&
          list[index].kind == BlockKind.heading) {
        final em = composer.sizeOf(next);
        final flow = VerticalFlow(
          composer,
          at,
          _rawBand.size,
          rotate: !authoredVertical,
          local: false,
        );
        final area = flow.content(_rawBand);
        final width = math.max(
          1.0,
          viewport.width - flow.leading - flow.trailing,
        );
        final img = verticalFigure(
          block: next,
          sourceIndex: at,
          tree: composer.tree,
          styles: composer.styles,
          viewport: Size(width, area.height),
          fontSize: em,
          containerWidth: composer.measurer.imageContainerWidth(next),
          allowDecoration:
              list.elementAtOrNull(at + 1)?.kind != BlockKind.caption,
          authoredVertical: authoredVertical,
          standalone: false,
          repeated: (_imageCounts[next.resourcePath] ?? 0) > 1,
        );
        if (img.block.imageFit?.quarterTurn != true &&
            img.side == VerticalImageSide.left) {
          final factor = canCompactIllustration(img.block, composer.tree)
              ? minimumCompactImageScale
              : 1.0;
          final gap = em * .32 + img.insets.horizontal;
          var keep =
              img.size.width * factor + gap + flow.leading + flow.trailing;
          final caption = _figureCaption(next, at + 1, img);
          if (caption != null) {
            final (label, _, stride, columns, frame) = await _captionLayout(
              at + 1,
              caption,
              em,
              width,
            );
            final frameWidth = frame?.edges.horizontal ?? 0.0;
            keep +=
                frameWidth +
                _captionReserve(
                  columns(area.height),
                  label.length,
                  stride,
                  img.size.width,
                  gap + frameWidth,
                  width,
                ).width;
          }
          // 整组在新页也放不下时，先保护两级标题。
          reserve = need + keep <= viewport.width + .001 ? keep : 0;
        }
      } else if (list[index].kind == BlockKind.heading &&
          next.kind == BlockKind.paragraph &&
          next.inlineImages.isEmpty) {
        final units = composer.units(at, composer.sizeOf(next));
        final room =
            _bandHeight -
            (composer.options.settings.indent ? composer.fontSize * 2 : 0);
        if (units.isNotEmpty && room > 0) {
          final fit = fitVerticalColumn(
            units,
            [for (final u in units) u.text],
            0,
            room,
            justify: false,
          );
          if (fit.next < units.length &&
              !(composer.tree.pageBreaks[next.id]?.contains(
                    units[fit.next].start,
                  ) ??
                  false) &&
              need + 2 * pitch <= viewport.width + .001) {
            reserve = 2 * pitch;
          }
        }
      }
      need += reserve;
    }
    if (need <= viewport.width + .001 && _available + .001 < need) _nextBand();
  }

  void _divider(
    ContentBlock block,
    int index,
    double em, {
    Offset Function(Size)? locate,
    Rect? parent,
  }) {
    final area = parent ?? _rawBand;
    final style = composer
        .styles?[composer.tree.authorStyleIdFor(index) ?? block.styleId ?? 0];
    // hr 没有文字 run。和横排一样，按分隔线自身字号换算 em 外距。
    final ctx = style == null
        ? LengthContext(
            fontSize: em,
            rootFontSize: composer.fontSize,
            reference: area.height,
          )
        : DisplayBoxLayout.context(style, composer.options, area.height);
    double px(Length? l) => l == null || l.isAuto ? 0 : l.resolve(ctx);
    final m = style?.block.margin;
    final box = style == null ? null : resolveBlockBox(style.box, ctx);
    final inset = (box?.insetLeft ?? 0.0) + (box?.insetRight ?? 0.0);
    final room = math.max(1.0, area.height - px(m?.left) - px(m?.right));
    final sizes = style == null
        ? null
        : BoxSizeResolver(ctx, style.size, box, parentHeight: area.width);
    // 和空装饰共用内容尺寸算法，边框仅在最后计入一次。
    final double natural = box == null
        ? math.min(room, em * 4.0)
        : math.max(0.0, room - inset);
    final length = ((sizes?.width.use(natural) ?? natural) + inset).clamp(
      1.0,
      room,
    );
    final thick =
        ((sizes?.height.use(0) ?? 0.0) +
                (box?.insetTop ?? 0.0) +
                (box?.insetBottom ?? 0.0))
            .clamp(1.0, math.max(1.0, area.width))
            .toDouble();
    if (locate == null && _right < thick && _start != null) _nextBand();
    final before = math.min(px(m?.top), math.max(0.0, _right - thick));
    final autoLeft = m?.left?.isAuto == true,
        autoRight = m?.right?.isAuto == true;
    final fraction = autoLeft != autoRight
        ? (autoLeft ? 1.0 : 0.0)
        : switch (style?.block.float) {
            FloatSpec.left => 0.0,
            FloatSpec.right => 1.0,
            _ => .5,
          };
    final size = Size(thick, length);
    final start =
        locate?.call(size) ??
        Offset(
          _right - before - thick,
          _rawBand.top + px(m?.left) + (room - length) * fraction,
        );
    final r = start & size;
    if (box == null) {
      _rules.add(r);
    } else {
      _locals.add((
        rect: r,
        box: rotateBookBox(box),
        top: true,
        bottom: true,
        right: true,
        left: true,
      ));
    }
    if (locate == null) _right = r.left - px(m?.bottom);
    _fragments.add(PageFragment.whole(blocks[index], y: r.top));
    _start ??= PageAnchor(blockId: block.id, utf16Offset: 0);
    _end = PageAnchor(
      blockId: block.id,
      utf16Offset: 0,
      affinity: LocatorAffinity.after,
    );
  }
}
