part of 'vertical_paginator.dart';

// 每个栏组只占当前页的一段。均衡时不移动前文，离开时按最宽一栏接排。
extension _VerticalBands on VerticalPaginator {
  int get _decorationsCount =>
      _frames.length +
      _locals.length +
      _rules.length +
      _inlineBounds.length +
      _repeated.length +
      _positionOrigins.length;

  void _resetBands() {
    _band = 0;
    _bandLeft = _bandRight = _right;
    _pieceStart = _pieces.length;
    _fragmentStart = _fragments.length;
    _decorationStart = _decorationsCount;
  }

  void _finishBands(bool tail, double? nextEdge) {
    if (_pieces.length == _pieceStart &&
        _fragments.length == _fragmentStart &&
        _decorationsCount == _decorationStart) {
      return;
    }
    _hadBands = true;
    _right = math.min(_bandLeft, nextEdge ?? _right);
    final fill = _columnGroup?.columnFill;
    if (_decorationsCount == _decorationStart &&
        _exclusions.isEmpty &&
        (fill == 'balance-all' || tail && fill != 'auto')) {
      final pieces = _pieceStart == 0 ? _pieces : _pieces.sublist(_pieceStart);
      final fragments = _fragmentStart == 0
          ? _fragments
          : _fragments.sublist(_fragmentStart);
      final gap = math.max(
        0.0,
        composer.fontSize * (composer.options.settings.lineHeight - 1),
      );
      _band = balanceVerticalBands(
        pieces: pieces,
        fragments: fragments,
        headings: _headings,
        width: _bandRight,
        pitch: _bandHeight + _bandGap,
        count: _bandCount,
        currentBand: _band,
        defaultGap: gap,
      );
      if (_pieceStart != 0) {
        _pieces.setRange(_pieceStart, _pieces.length, pieces);
      }
      if (_fragmentStart != 0) {
        _fragments.setRange(_fragmentStart, _fragments.length, fragments);
      }
      var edge = _bandRight;
      for (final p in pieces) {
        edge = math.min(edge, p.rect.left - p.rect.width * p.ink.sideSpace);
      }
      for (final f in fragments) {
        if (f.imagePlacement case final rect?) edge = math.min(edge, rect.left);
      }
      if (edge < _bandRight) _right = edge - gap;
    }
    if (_columnGroup?.columnRule == true) {
      final left = math.max(0.0, _right);
      for (var i = 1; i <= _band && left < _bandRight; i++) {
        _rules.add(
          Rect.fromLTWH(
            left,
            i * (_bandHeight + _bandGap) - _bandGap / 2,
            _bandRight - left,
            .75,
          ),
        );
      }
    }
  }

  void _setColumns(DisplayElement? group) {
    if (_columnGroup?.id == group?.id) return;
    if (_bandCount > 1) _finishBands(true, null);
    for (final rect in _exclusions) {
      _right = math.min(_right, rect.left);
    }
    _exclusions.clear();
    _previousMargin = const VerticalMargin.zero();
    if (_start != null &&
        _right < composer.fontSize * composer.options.settings.lineHeight) {
      // 旧栏组已完成，避免换页时重复均衡和画分隔线。
      _bandCount = 1;
      _flush(tail: true);
    }
    _columnGroup = group;
    _resetBands();
    final size = composer.fontSize;
    final maxBands = math.max(1, (viewport.height / (size * 4)).floor());
    _bandCount = math.min(group?.columnCount ?? 1, maxBands);
    final gap = StyleParser.length(group?.columnGap ?? '')?.resolve(
      LengthContext(
        fontSize: size,
        rootFontSize: size,
        reference: viewport.height,
      ),
    );
    _bandGap = (gap ?? size).clamp(0.0, viewport.height / (_bandCount * 3));
  }

  void _nextBand() {
    // 跨列的边框需要画到纸边，正文接续仍然使用实际消耗的宽度。
    final nextEdge = _flow?.placed == false ? _flow!.right : _right;
    _finish(more: true);
    _containerStarts.clear();
    if (_bandCount > 1) _bandLeft = math.min(_bandLeft, nextEdge);
    if (++_band >= _bandCount) {
      _band--;
      _flush(nextEdge: nextEdge);
    }
    final origin = _bandCount > 1 ? _bandRight : viewport.width;
    _right = _flow?.begin(origin) ?? origin;
    _exclusions.clear();
  }
}
