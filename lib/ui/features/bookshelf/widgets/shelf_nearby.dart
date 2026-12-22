import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../../domain/models/book.dart';
import '../../../core/widgets/book_cover.dart';

/// Flutter 已为视口前后各创建一屏。只在前进方向多读一小段图片，不提前构建整排组件。
class ShelfNearby extends StatefulWidget {
  const ShelfNearby({
    super.key,
    required this.scroll,
    this.entrance,
    required this.books,
    required this.coverPath,
    required this.columns,
    required this.width,
    required this.rowHeight,
    required this.child,
  });

  final ScrollController scroll;
  final Animation<double>? entrance;
  final List<Book> books;
  final String? Function(Book) coverPath;
  final int columns;
  final double width, rowHeight;
  final Widget child;

  @override
  State<ShelfNearby> createState() => _ShelfNearbyState();
}

class _ShelfNearbyState extends State<ShelfNearby> with WidgetsBindingObserver {
  // 已离开布局区的条目随时可能因回滑再次使用。只保留最近创建的少量条目，
  // 让书库规模和常驻的组件数无关。导入、筛选和主题变化仍由原组件处理。
  final _recent = <_ShelfEntryState>{};
  bool _scheduled = false;

  void _remember(_ShelfEntryState entry) {
    _recent.add(entry);
    if (_recent.length <= 72 || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _trim(72);
    });
  }

  void _trim(int limit) {
    while (_recent.length > limit) {
      final entry = _recent.first;
      _recent.remove(entry);
      entry.release();
    }
  }

  @override
  void didHaveMemoryPressure() => _trim(0);

  double _last = 0;
  int _step = 1;
  (int, int)? _window;
  final _pending = <ImageProvider>[];
  ImageProvider? _loading;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.entrance?.addStatusListener(_onEntrance);
    widget.scroll.addListener(_changed);
  }

  @override
  void didUpdateWidget(ShelfNearby oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entrance != widget.entrance) {
      oldWidget.entrance?.removeStatusListener(_onEntrance);
      widget.entrance?.addStatusListener(_onEntrance);
    }
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_changed);
      widget.scroll.addListener(_changed);
    }
    _window = null;
    _pending.clear();
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_changed);
    widget.entrance?.removeStatusListener(_onEntrance);
    _pending.clear();
    WidgetsBinding.instance.removeObserver(this);
    _recent.clear();
    super.dispose();
  }

  void _onEntrance(AnimationStatus status) {
    // 切换筛选也可能在构建时结束动画，等布局完成后只预读新的列表。
    if (status == AnimationStatus.completed && _window == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
    }
  }

  void _changed() {
    if (!mounted || !widget.scroll.hasClients) return;
    final p = widget.scroll.position;
    if (!p.hasContentDimensions || p.viewportDimension <= 0) return;
    // 首屏及紧邻的一屏已经由列表自身准备。开屏时先不争抢第三屏的解码，
    // 实际有滚动位移就按原方向逻辑立即预读，静止时由入场结束触发。
    if (_window == null &&
        p.pixels == 0 &&
        widget.entrance?.isCompleted == false) {
      return;
    }
    if (p.pixels != _last) _step = p.pixels > _last ? 1 : -1;
    _last = p.pixels;
    final edge = _last + (_step > 0 ? 2 : -1) * p.viewportDimension;
    final row = (edge / widget.rowHeight).floor();
    if (_window == (row, _step)) return;
    _window = (row, _step);
    _pending.clear();
    final count = math.min(
      12,
      (p.viewportDimension / widget.rowHeight).ceil() * widget.columns,
    );
    final first = _step > 0
        ? row * widget.columns
        : (row + 1) * widget.columns - 1;
    final density = MediaQuery.devicePixelRatioOf(context);
    for (var k = 0; k < count; k++) {
      final i = first + k * _step;
      if (i < 0 || i >= widget.books.length) break;
      final b = widget.books[i];
      final path = widget.coverPath(b);
      if (path == null) continue;
      final image = BookCover.shelfFile(
        path,
        widget.width,
        density,
        custom: b.coverChoice?.imagePath != null,
      );
      if (_loading != image &&
          !PaintingBinding.instance.imageCache.containsKey(image)) {
        _pending.add(image);
      }
    }
    _pump();
  }

  // 同时只预读一张，避免变向时多个解码任务和正在显示的封面争用资源。
  // 已经开始的预读完成后只取新方向上的下一张。
  void _pump() {
    if (_loading != null || _pending.isEmpty) return;
    final image = _pending.removeAt(0);
    _loading = image;
    precacheImage(image, context, onError: (_, _) {}).whenComplete(() {
      _loading = null;
      if (mounted) _pump();
    });
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
    return widget.child;
  }
}

class ShelfEntry extends StatefulWidget {
  const ShelfEntry({required super.key, required this.child});
  final Widget child;

  @override
  State<ShelfEntry> createState() => _ShelfEntryState();
}

class _ShelfEntryState extends State<ShelfEntry>
    with AutomaticKeepAliveClientMixin {
  late final _shelf = context.findAncestorStateOfType<_ShelfNearbyState>()!;
  bool _retained = true;

  @override
  bool get wantKeepAlive => _retained;

  @override
  void initState() {
    super.initState();
    _shelf._remember(this);
  }

  void release() {
    _retained = false;
    updateKeepAlive();
  }

  @override
  void dispose() {
    _shelf._recent.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 不改变网格位置、列宽和滚动距离。把缓存边缘一整排的建立与回收
/// 分摊到滑过这一排的过程里，每移动一格的距离就准备一本。
class ShelfGridDelegate extends SliverGridDelegateWithFixedCrossAxisCount {
  const ShelfGridDelegate({
    required super.crossAxisCount,
    required super.mainAxisSpacing,
    required super.crossAxisSpacing,
    required super.childAspectRatio,
  });

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final grid = super.getLayout(constraints) as SliverGridRegularTileLayout;
    return _ShelfGridLayout(grid);
  }
}

class _ShelfGridLayout extends SliverGridRegularTileLayout {
  _ShelfGridLayout(SliverGridRegularTileLayout grid)
    : super(
        crossAxisCount: grid.crossAxisCount,
        mainAxisStride: grid.mainAxisStride,
        crossAxisStride: grid.crossAxisStride,
        childMainAxisExtent: grid.childMainAxisExtent,
        childCrossAxisExtent: grid.childCrossAxisExtent,
        reverseCrossAxis: grid.reverseCrossAxis,
      );

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) => math.max(
    0,
    (scrollOffset / mainAxisStride * crossAxisCount).floor() -
        crossAxisCount +
        1,
  );

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) => math.max(
    0,
    (scrollOffset / mainAxisStride * crossAxisCount).ceil() +
        crossAxisCount -
        2,
  );
}
