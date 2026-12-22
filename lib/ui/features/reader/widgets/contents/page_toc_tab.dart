import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/gt_tokens.dart';
import '../../../../core/widgets/gt_button.dart';
import '../../../../core/widgets/book_loading.dart';
import 'toc_tab.dart';
import 'toc_scrollbar.dart';

/// PDF 原页和图片集共用同一个目录，格式差异只留在取图和跳页处。
class PageTocTab extends StatefulWidget {
  const PageTocTab({
    super.key,
    required this.bookId,
    required this.pageCount,
    required this.currentPage,
    required this.loadThumbnail,
    required this.onOpen,
    required this.viewButtonKey,
    this.onJumped,
    this.query = '',
    this.onListChanged,
  });

  final String bookId;
  final int pageCount, currentPage;
  final Future<Uint8List> Function(int index) loadThumbnail;
  final ValueChanged<int> onOpen;
  final Key viewButtonKey;
  final VoidCallback? onJumped;
  final String query;
  final ValueChanged<bool>? onListChanged;

  @override
  State<PageTocTab> createState() => _PageTocTabState();
}

class _PageTocTabState extends State<PageTocTab> {
  bool _thumbnails = true, _descending = false;
  ScrollController? _scroll;
  (int, bool)? _gridRevision;
  final _images = <int, Uint8List>{};
  Future<void> _thumbnailChain = Future.value();

  Future<Uint8List?> _thumbnail(int index, bool Function() isInGrid) {
    final cached = _images[index];
    if (cached != null) return SynchronousFuture(cached);

    // 每次只渲染一页。格子离开网格预加载范围后直接跳过，避免抢占跳页所需的资源。
    final request = _thumbnailChain.then<Uint8List?>((_) async {
      if (!mounted || !isInGrid()) return null;
      final ready = _images[index];
      if (ready != null) return ready;
      final bytes = await widget.loadThumbnail(index);
      // 格子自己持有请求结果，这里只限制可供再次进入目录时复用的成品缓存。
      _images[index] = bytes;
      if (_images.length > 32) {
        _images.remove(_images.keys.first);
      }
      return bytes;
    });
    _thumbnailChain = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final toggle = GtButton(
      key: widget.viewButtonKey,
      style: GtButton.compactStyle,
      onPressed: () {
        setState(() => _thumbnails = !_thumbnails);
        widget.onListChanged?.call(!_thumbnails);
      },
      child: Text(
        _thumbnails ? '缩略图' : '列表',
        style: GtText.caption(colors.actionPrimary).copyWith(fontSize: 12),
      ),
    );
    if (!_thumbnails) {
      return TocTab(
        bookId: widget.bookId,
        query: widget.query,
        onJumped: widget.onJumped,
        leadingAction: toggle,
        descending: _descending,
        onOrderChanged: () => setState(() => _descending = !_descending),
      );
    }
    final count = widget.pageCount;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            GtSpacing.s5,
            GtSpacing.s2,
            GtSpacing.s3,
            GtSpacing.s1,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共$count页',
                  style: GtText.caption(colors.textMuted)
                      .copyWith(fontSize: 12),
                ),
              ),
              toggle,
              GtButton(
                key: const Key('toc-order-button'),
                style: GtButton.compactStyle,
                onPressed: () => setState(() => _descending = !_descending),
                child: Text(
                  _descending ? '倒序' : '正序',
                  style: GtText.caption(colors.actionPrimary)
                      .copyWith(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = (constraints.maxWidth / 120).floor().clamp(2, 6);
              final itemWidth =
                  (constraints.maxWidth -
                      20 -
                      TocScrollbar.gutter -
                      (columns - 1) * 12) /
                  columns;
              final height = itemWidth / .7 + 28;
              final revision = (columns, _descending);
              if (_gridRevision != revision) {
                _gridRevision = revision;
                final old = _scroll;
                final position = _descending
                    ? count - 1 - widget.currentPage
                    : widget.currentPage;
                final rowExtent = height + 12;
                final rows = (count + columns - 1) ~/ columns;
                final lastOffset = (rows * rowExtent - constraints.maxHeight)
                    .clamp(0.0, double.infinity);
                final offset = ((position ~/ columns) * rowExtent).clamp(
                  0.0,
                  lastOffset,
                );
                _scroll = ScrollController(initialScrollOffset: offset);
                if (old != null) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => old.dispose(),
                  );
                }
              }
              return TocScrollbar(
                key: ObjectKey(_scroll),
                controller: _scroll!,
                child: GridView.builder(
                  controller: _scroll,
                  addAutomaticKeepAlives: false,
                  padding: const EdgeInsets.fromLTRB(
                    20,
                    8,
                    TocScrollbar.gutter,
                    12,
                  ),
                  itemCount: count,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: height,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemBuilder: (context, position) {
                    final index = _descending ? count - 1 - position : position;
                    final selected = index == widget.currentPage;
                    return GtButton.raw(
                      key: ValueKey(index),
                      onPressed: () => widget.onOpen(index),
                      child: Column(
                        children: [
                          Expanded(
                            child: Container(
                              width: double.infinity,
                              decoration: BoxDecoration(
                                color: colors.subtle,
                                border: Border.all(
                                  color: selected
                                      ? colors.actionPrimary
                                      : colors.borderSubtle,
                                  width: selected ? 2 : 1,
                                ),
                              ),
                              child: _PageThumbnail(
                                load: (isInGrid) => _thumbnail(index, isInGrid),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${index + 1}',
                            style: GtText.caption(
                              selected
                                  ? colors.actionPrimary
                                  : colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PageThumbnail extends StatefulWidget {
  const _PageThumbnail({required this.load});

  final Future<Uint8List?> Function(bool Function() isInGrid) load;

  @override
  State<_PageThumbnail> createState() => _PageThumbnailState();
}

class _PageThumbnailState extends State<_PageThumbnail> {
  late var _image = _load();

  Future<Uint8List?> _load() => widget.load(() => mounted);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _image,
    builder: (_, snapshot) {
      final bytes = snapshot.data;
      if (bytes != null) return Image.memory(bytes, fit: BoxFit.contain);
      if (snapshot.connectionState == ConnectionState.done &&
          snapshot.hasError) {
        return IconButton(
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() => _image = _load()),
        );
      }
      return const Center(child: FittedBox(child: BookLoading()));
    },
  );
}
