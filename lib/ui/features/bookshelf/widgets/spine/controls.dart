part of 'spine_shelf.dart';

extension _ShelfControls on _SpineShelfState {
  Widget infoBlock(Book b, bool tiny, bool phone) {
    final percent = b.finished ? 100.0 : (b.readProgress ?? 0.0);
    final muted = context.gtColors.textMuted;
    final accent = context.gtColors.actionPrimary;
    final style = TextStyle(
      fontSize: tiny
          ? 10
          : phone
          ? 11
          : 12,
      height: 1.2,
      fontWeight: FontWeight.w500,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    Widget tag(String text, {bool progress = false}) {
      final color = progress ? accent : muted;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: color.withValues(alpha: .094),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: tiny ? 2 : 4, horizontal: 8),
          child: progress
              ? Stack(
                  alignment: Alignment.center,
                  children: [
                    ExcludeSemantics(
                      child: Opacity(
                        opacity: 0,
                        child: Text('00.00%', style: style),
                      ),
                    ),
                    Positioned.fill(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          text,
                          key: const Key('percentage'),
                          style: style.copyWith(color: color),
                        ),
                      ),
                    ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (b.isOnline) ...[
                      Icon(
                        Icons.cloud_outlined,
                        size: style.fontSize! + 1,
                        color: muted,
                        semanticLabel: '在线书籍',
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(text, style: style.copyWith(color: color)),
                  ],
                ),
        ),
      );
    }

    return Padding(
      // 三行文字缩小后把省下的行高留在上方，避免书架跟着再下移。
      padding: EdgeInsets.fromLTRB(16, phone && !tiny ? 6 : 0, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            b.title,
            key: const Key('title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.gtColors.home.title,
              fontSize: tiny
                  ? 15
                  : phone
                  ? 18
                  : 21,
              height: 1.24,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tiny ? 1 : 6),
          Text(
            b.author.isEmpty ? '未知作者' : b.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: tiny
                  ? 11
                  : phone
                  ? 13
                  : 14,
              height: 1.28,
              color: muted,
            ),
          ),
          SizedBox(height: tiny ? 3 : 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              tag(b.format.label),
              const SizedBox(width: 7),
              KeyedSubtree(
                key: const Key('progressTag'),
                child: tag('${percent.toStringAsFixed(2)}%', progress: true),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget bookNavigation(List<Book> rows, bool tiny) {
    final n = rows.length, active = position.round() % n;
    Widget arrow(int delta) => IconButton(
      key: Key(delta < 0 ? 'previous' : 'next'),
      onPressed: n < 2 ? null : () => step(delta),
      icon: GtIcon(
        delta < 0 ? GtIcons.chevronLeft : GtIcons.chevronRight,
        size: 19,
        color: n < 2
            ? context.gtColors.textMuted
            : context.gtColors.textPrimary,
      ),
    );
    return Column(
      key: const Key('navigation'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            arrow(-1),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: min(wide ? 300.0 : 208.0, max(48.0, n * 12.0)),
                ),
                child: LayoutBuilder(
                  builder: (context, box) {
                    void select(double x) {
                      if (n <= 1 || menu) return;
                      final span = min(box.maxWidth, n * 12.0);
                      final next = ((x - (box.maxWidth - span) / 2) / span * n)
                          .floor()
                          .clamp(0, n - 1);
                      final delta = next - active;
                      final index =
                          position.round() +
                          (delta.abs() > n / 2
                              ? delta - delta.sign * n
                              : delta);
                      if (goal != index || !motion.isAnimating) go(index);
                    }

                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: const Key('tracks'),
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (e) => select(e.localPosition.dx),
                        onHorizontalDragUpdate: (e) =>
                            select(e.localPosition.dx),
                        child: RepaintBoundary(
                          child: CustomPaint(
                            foregroundPainter: _BookPointer(
                              n,
                              offset,
                              cache.marker(
                                rows[active],
                                context.gtColors.textPrimary,
                              ),
                            ),
                            // 书目和宽度不变时，所有灰色刻度只画一次。
                            child: SnapshotWidget(
                              key: ObjectKey(rows),
                              controller: marks,
                              autoresize: true,
                              child: CustomPaint(
                                size: Size(box.maxWidth, 40),
                                painter: _BookMarks(rows),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            arrow(1),
          ],
        ),
        Text(
          '${active + 1} / $n',
          key: const Key('count'),
          style: TextStyle(
            color: context.gtColors.textMuted,
            fontSize: 12,
            height: 1.15,
            letterSpacing: .65,
            fontFeatures: [ui.FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget panelFor(Book b, bool tiny) {
    final primary = context.gtColors.home.title;
    Widget action(String name, String icon) {
      final color = name == '删除' ? context.gtColors.danger : primary;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => perform(b, name),
          child: SizedBox(
            height: tiny ? 32 : (wide ? 46 : 40),
            child: Row(
              children: [
                // 同列共用相同的起点，短标签不再单独居中。
                const Spacer(),
                Flexible(
                  flex: 5,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        GtIcon(icon, size: tiny ? 16 : 20, color: color),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            name,
                            style: TextStyle(
                              fontSize: tiny ? 12 : 14,
                              color: color,
                            ),
                            maxLines: 1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return TapRegion(
      key: const Key('singleActions'),
      consumeOutsideTaps: true,
      onTapOutside: (_) {
        if (menu) closePanel();
      },
      child: Padding(
        // 弧形导航的圆钮超出布局上沿，给圆钮和阴影预留间隔。
        padding: EdgeInsets.fromLTRB(20, 0, 20, wide ? 0 : 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 346),
          child: Material(
            key: const Key('actionSurface'),
            borderRadius: BorderRadius.circular(20),
            color: context.gtColors.surface,
            shadowColor: const Color(0x380e2540),
            elevation: 10,
            child: Padding(
              padding: EdgeInsets.all(tiny ? 3 : (wide ? 6 : 4)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      action('分组', GtIcons.folderInput),
                      action('自定义封面', GtIcons.customCover),
                    ],
                  ),
                  Row(
                    children: [
                      action('书籍详情', GtIcons.bookDetails),
                      action('删除', GtIcons.trash),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// 一册一条。超过物理像素可分辨数量时分桶绘制，命中仍按完整书目计算。
({int count, double line, double span, double left}) _trackLayout(
  int n,
  double width,
) {
  final count = min(n, max(1, (width / 1.6).floor()));
  final span = min(width, count * 12.0);
  return (
    count: count,
    line: (width / count * .36).clamp(.8, 3.6),
    span: span,
    left: (width - span) / 2,
  );
}

class _BookMarks extends CustomPainter {
  final List<Book> rows;
  _BookMarks(this.rows);
  @override
  void paint(Canvas c, Size size) {
    final n = rows.length;
    final (:count, :line, :span, :left) = _trackLayout(n, size.width);
    final paint = Paint()..color = const Color(0xffbcc3ca);
    final mid = size.height / 2;
    for (int i = 0; i < count; i++) {
      final b = rows[(i * n / count).floor()];
      final h = 7.0 + (bookHeight(b) - .75) * 46;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(left + (i + .5) * span / count, mid),
            width: line,
            height: h,
          ),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BookMarks old) => !identical(rows, old.rows);
}

class _BookPointer extends CustomPainter {
  final int n;
  final ValueNotifier<double> offset;
  final Color color;
  _BookPointer(this.n, this.offset, this.color) : super(repaint: offset);

  @override
  void paint(Canvas c, Size size) {
    final (:line, :span, :left, count: _) = _trackLayout(n, size.width);
    final mid = size.height / 2;
    final paint = Paint()..color = color;
    final x = left + ((offset.value % n) + .5) * span / n;
    for (final p in [x, x - span]) {
      if (p < left || p > left + span) continue;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(p, mid),
            width: max(2.4, line),
            height: 26,
          ),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BookPointer old) =>
      n != old.n || color != old.color || offset != old.offset;
}
