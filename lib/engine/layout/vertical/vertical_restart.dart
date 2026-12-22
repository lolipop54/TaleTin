part of 'vertical_paginator.dart';

final _latinBoundary = RegExp(r'^[a-zA-Z\u00ad\u200b]');

class InvalidVerticalRestart implements Exception {
  const InvalidVerticalRestart();
}

/// 页码相对于当前分节，偏移始终是原文 UTF-16。只记录没有未闭合排版状态的列首。
class VerticalRestart {
  VerticalRestart(this.store, this.book, this.key, this.base);
  final LayoutCheckpointStore store;
  final String book, key;
  final int base;
  final _rows = <List<int>>[];
  int _saved = 0;
  int get skipped => _skipped;
  int _skipped = 0;
  void record(int absolute, int index, int offset) {
    final page = absolute - base;
    if (page <= 0 || _rows.isNotEmpty && _rows.last.first >= page) return;
    _rows.add([page, index, offset]);
  }

  void save({bool force = false}) {
    if (_rows.length <= _saved || !force && _rows.length - _saved < 32) return;
    _saved = _rows.length;
    // 使用现有压缩、校验及按书清理流程，避免序列化画笔、字形或用户阅读数据。
    unawaited(
      store.write(book, key, {
        'cursor': _rows.last.first,
        'vertical': 1,
        'blocks': [
          for (final row in _rows) {'point': row},
        ],
      }),
    );
  }

  Future<void> seek(
    VerticalPaginator pager,
    Locator? target,
    int? page,
    bool end,
  ) async {
    final order = pager.composer.tree.blockIndexById[target?.blockId];
    if (!end && order == null && (page ?? base) <= base) return;
    final data = await store.read(book, key);
    if (data == null || data['vertical'] != 1 || data['blocks'] is! List) {
      return;
    }
    final blocks = pager.composer.content.blocks;
    final prior = <List<int>>[];
    for (final item in data['blocks'] as List) {
      if (item case {'point': [int p, int b, int o]}) {
        if (p <= 0 ||
            b < 0 ||
            b >= blocks.length ||
            o < 0 ||
            o >= blocks[b].runLength ||
            blocks[b].kind != BlockKind.paragraph) {
          return;
        }
        if (prior.isNotEmpty) {
          final last = prior.last;
          if (p <= last[0] || b < last[1] || b == last[1] && o <= last[2]) {
            return;
          }
        }
        if (!end &&
            (order == null
                ? p + base > (page ?? base)
                : b > order || b == order && o > target!.utf16Offset)) {
          break;
        }
        prior.add([p, b, o]);
      } else {
        return;
      }
    }
    if (prior.isEmpty) return;
    // 留出前一页用于校对边界和向前翻页。回翻到更早范围时重新定位。
    if (prior.length > 1 && !end) prior.removeLast();
    _rows.addAll(prior);
    _saved = prior.length;
    final [p, b, o] = prior.last;
    _skipped = p;
    pager
      ..firstPage = base + p
      .._cursor = b
      .._startOffset = o
      .._title = null;
  }
}

extension VerticalPositionRestart on VerticalPaginator {
  /// 重定位只重建页、列、表格位置。同一分段的样式、字体和字形仍由一个分页器负责。
  Future<VerticalPaginator> restartForPosition(
    VerticalRestart point, {
    required String title,
    required Locator? target,
    required int? page,
    required bool end,
    required bool disk,
  }) async {
    final reuse =
        !_closed &&
        _tableWork == null &&
        _countFont == null &&
        _fontRevision == ReadingFonts.environmentRevision;
    final next = reuse
        ? (VerticalPaginator._(composer, null).._prepare(title))
        : await VerticalPaginator.open(
            composer.content,
            composer.options,
            title: title,
            measurements: composer.measurements,
          );
    next.firstPage = point.base;
    next.restart = point;
    try {
      if (disk) await point.seek(next, target, page, end);
    } catch (_) {
      // 断点读取失败时，原分页器仍可继续排版，不能顺带关闭它的字体。
      if (!reuse) next.close();
      rethrow;
    }
    if (reuse) {
      // 在同一个串行排版任务内交接。旧页只保存绘制结果，字体由新分页器释放。
      _closed = true;
    } else {
      close();
    }
    return next;
  }
}
