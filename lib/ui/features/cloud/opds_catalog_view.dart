part of 'opds_view.dart';

class _Catalog extends StatefulWidget {
  const _Catalog({super.key, required this.model});
  final OpdsModel model;
  @override
  State<_Catalog> createState() => _CatalogState();
}

class _CatalogState extends State<_Catalog> {
  OpdsModel get model => widget.model;
  late final page = model.page;
  late final controller = ScrollController(
    initialScrollOffset: page.offset,
    keepScrollOffset: false,
  )..addListener(_scroll);
  bool scheduled = false;
  void _scroll() {
    if (!controller.hasClients) return;
    page.offset = controller.offset;
    _next();
  }

  void _next() {
    if (scheduled ||
        page.next == null ||
        page.sections.isEmpty ||
        model.more ||
        model.moreError != null ||
        model.loading) {
      return;
    }
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (mounted &&
          controller.hasClients &&
          model.page == page &&
          model.moreError == null &&
          controller.position.extentAfter < 240) {
        unawaited(model.moreBooks());
      }
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _next();
    final colors = context.gtColors;
    return LayoutBuilder(
      builder: (context, box) {
        const side = 18.0, gap = 16.0;
        final columns = ((box.maxWidth - side * 2 + gap) / 120).round().clamp(
          2,
          6,
        );
        final width = (box.maxWidth - side * 2 - (columns - 1) * gap) / columns;
        final delegate = SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent:
              BookTile.contentHeightFor(
                width,
                MediaQuery.textScalerOf(context),
              ) +
              2,
          crossAxisSpacing: gap,
          mainAxisSpacing: 16,
        );
        final scroll = CustomScrollView(
          controller: controller,
          physics: page.next == null
              ? null
              : const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (page.previous case final previous?)
              SliverToBoxAdapter(
                child: Center(
                  child: GtButton(
                    onPressed: () => model.browse(previous, focus: page.focus),
                    child: const Text('上一页'),
                  ),
                ),
              ),
            for (final section in page.sections) ...[
              if (page.focus == null &&
                  (section.title.isNotEmpty || section.more != null))
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            section.title,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (section.more != null || page.overview)
                          GtButton(
                            onPressed: () => section.more != null
                                ? model.browse(section.more!)
                                : model.showSection(section),
                            child: const Text('全部'),
                          ),
                      ],
                    ),
                  ),
                ),
              if (section.navigation.isNotEmpty)
                _navigation(
                  page.overview &&
                          section.title.isNotEmpty &&
                          section.navigation.length > 5
                      ? section.navigation.sublist(0, 5)
                      : section.navigation,
                  delegate,
                  width,
                ),
              if (section.books.isNotEmpty)
                _tiles(section.books.length, delegate, (context, index) {
                  final item = section.books[index];
                  final status = model.status(item);
                  return _Tile(
                    model: model,
                    width: width,
                    title: item.title,
                    author: item.author,
                    url: item.thumbnail ?? item.cover,
                    fallback: item.cover,
                    online: status.online,
                    local: status.local,
                    format: item.files.firstOrNull?.format,
                    tap: () => model.openDetails(item),
                  );
                }),
            ],
            if (page.sections.isEmpty && page.next == null)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('暂无书目')),
              ),
            if (model.moreError != null)
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    Text(
                      model.moreError!,
                      style: TextStyle(color: colors.danger),
                    ),
                    GtButton(
                      onPressed: model.moreBooks,
                      child: const Text('重新加载'),
                    ),
                  ],
                ),
              )
            else if (model.more)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: LinearProgressIndicator(),
                ),
              )
            else if (page.next != null)
              SliverToBoxAdapter(
                child: Center(
                  child: GtButton(
                    onPressed: model.moreBooks,
                    child: const Text('下一页'),
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 18)),
          ],
        );
        return RefreshIndicator(
          notificationPredicate: (event) =>
              event.depth == 0 && page.next != null && !model.loading,
          onRefresh: model.moreBooks,
          color: colors.actionPrimary,
          backgroundColor: colors.canvas,
          child: scroll,
        );
      },
    );
  }

  Widget _tiles(
    int count,
    SliverGridDelegate delegate,
    IndexedWidgetBuilder builder,
  ) => SliverPadding(
    padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
    sliver: model.grid
        ? SliverGrid.builder(
            gridDelegate: delegate,
            itemBuilder: builder,
            itemCount: count,
          )
        : SliverList.builder(itemBuilder: builder, itemCount: count),
  );

  Widget _navigation(
    List<OpdsLink> links,
    SliverGridDelegate delegate,
    double width,
  ) {
    // Kavita 的系列属于导航，不是完整文件。保留封面和作者，点击仍进入卷册。
    if (links.any((link) => link.thumbnail != null)) {
      return _tiles(links.length, delegate, (_, i) {
        final link = links[i];
        return _Tile(
          model: model,
          width: width,
          title: link.title,
          author: link.author,
          url: link.thumbnail,
          tap: () => model.browse(link.url),
        );
      });
    }
    final colors = context.gtColors;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
      sliver: SliverList.builder(
        itemCount: links.length,
        itemBuilder: (context, index) {
          final link = links[index];
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Material(
              color: colors.surface,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(14),
              child: ListTile(
                onTap: () => model.browse(link.url),
                leading: GtIcon(
                  GtIcons.cloudFolder,
                  color: colors.actionPrimary,
                ),
                title: Text(
                  link.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textPrimary, fontSize: 16),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (link.count != null)
                      Text(
                        '${link.count}',
                        style: TextStyle(color: colors.textMuted),
                      ),
                    GtIcon(GtIcons.cloudChevron, color: colors.textSecondary),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.model,
    required this.title,
    required this.author,
    required this.url,
    required this.tap,
    required this.width,
    this.format,
    this.fallback,
    this.local = false,
    this.online = false,
  });
  final OpdsModel model;
  final String title, author;
  final Uri? url, fallback;
  final BookFormat? format;
  final VoidCallback tap;
  final double width;
  final bool local, online;

  @override
  Widget build(BuildContext context) {
    final grid = model.grid;
    final colors = context.gtColors;
    final w = grid ? width : 56.0;
    final cover = _Cover(
      model: model,
      title: title,
      author: author,
      url: url,
      fallback: fallback,
      width: w,
      local: local,
      online: online,
      format: format,
    );
    final name = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: grid ? BookTile.titleFontSize : 15,
        height: BookTile.titleLineHeight,
        color: colors.textPrimary,
      ),
    );
    final by = Text(
      author,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: grid ? BookTile.authorFontSize : 13,
        height: BookTile.authorLineHeight,
        color: colors.textSecondary,
      ),
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (grid)
          SizedBox(
            height: BookTile.titleBlockHeight(MediaQuery.textScalerOf(context)),
            child: name,
          )
        else
          name,
        const SizedBox(height: GtSpacing.s1),
        by,
      ],
    );
    return InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(8),
      child: grid
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                cover,
                const SizedBox(height: GtSpacing.s2),
                text,
              ],
            )
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  cover,
                  const SizedBox(width: 14),
                  Expanded(child: text),
                  GtIcon(GtIcons.cloudChevron, color: colors.textMuted),
                ],
              ),
            ),
    );
  }
}

class _Cover extends StatefulWidget {
  const _Cover({
    required this.model,
    required this.title,
    required this.author,
    required this.width,
    this.format,
    this.url,
    this.fallback,
    this.local = false,
    this.online = false,
  });
  final OpdsModel model;
  final String title, author;
  final Uri? url, fallback;
  final BookFormat? format;
  final double width;
  final bool local, online;
  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  Uint8List? bytes;
  int sequence = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_Cover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.fallback != widget.fallback ||
        widget.model != oldWidget.model) {
      bytes = null;
      _load();
    }
  }

  Future<void> _load() async {
    final token = ++sequence;
    // 从详情返回时直接使用上次的图片，详情大图到达前沿用列表缩略图。
    bytes = widget.model.cachedImage(widget.url);
    if (bytes != null) return;
    bytes = widget.model.cachedImage(widget.fallback);
    for (final uri in {?widget.url, ?widget.fallback}) {
      try {
        final data = await widget.model.cover(
          uri,
          () => mounted && token == sequence,
        );
        if (mounted && token == sequence) setState(() => bytes = data);
        return;
      } on Object {
        if (!mounted || token != sequence) return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return SizedBox(
      width: widget.width,
      height: widget.width / GtSize.shelfBookRatio,
      child: Stack(
        fit: StackFit.expand,
        children: [
          BookCover(
            bookId: 'opds-${widget.title}',
            title: widget.title,
            author: widget.author,
            bound: true,
            displayWidth: widget.width,
            format: widget.format,
            imageBytes: bytes,
            online: widget.online,
          ),
          if (widget.local || widget.online)
            Positioned(
              right: 5,
              top: 5,
              child: Semantics(
                label: widget.local ? '已下载' : '已在书架',
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.canvas,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: GtIcon(
                      widget.local ? GtIcons.check : GtIcons.cloudDrive,
                      size: 15,
                      color: colors.actionPrimary,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
