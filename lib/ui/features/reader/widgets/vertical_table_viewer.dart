import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../engine/layout/vertical/vertical_page.dart';
import 'page_canvas.dart';
import 'prepared_page.dart';

/// 只有放不下整张图表的页面才进入这里。查看期间不修改正文页号和阅读位置。
Future<void> showVerticalTable(
  BuildContext context,
  PageCanvas page,
  VerticalTableView table,
  PreparedPage? current,
) async {
  final material =
      current != null &&
          identical(current.page.layout, page.layout) &&
          current.page.pageIndex == page.pageIndex
      ? current.cloneFor(page)
      : await PreparedPage.load(page, createLocalImageConfiguration(context));
  try {
    if (!context.mounted) return;
    final route = DialogRoute<void>(
      context: context,
      builder: (context) => _TableWindow(material, table),
    );
    await Navigator.of(context).push(route);
    await route.completed;
  } finally {
    material.dispose();
  }
}

class _TableWindow extends StatefulWidget {
  const _TableWindow(this.material, this.table);
  final PreparedPage material;
  final VerticalTableView table;

  @override
  State<_TableWindow> createState() => _TableWindowState();
}

class _TableWindowState extends State<_TableWindow> {
  final _transform = TransformationController();
  Size? _viewport;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.material.page.theme;
    return Material(
      color: widget.material.backdrop,
      child: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                key: const ValueKey('vertical-table-close'),
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close, color: theme.primary),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  const padding = 12.0;
                  final viewport = box.biggest;
                  final natural =
                      widget.table.preview.size / widget.table.scale;
                  final size = Size(
                    math.max(viewport.width, natural.width + 2 * padding),
                    math.max(viewport.height, natural.height + 2 * padding),
                  );
                  if (_viewport != viewport) {
                    _viewport = viewport;
                    // 表头在最右，首次打开和窗口改变后都从右上开始读。
                    _transform.value = Matrix4.identity()
                      ..setTranslationRaw(viewport.width - size.width, 0, 0);
                  }
                  return InteractiveViewer(
                    key: const ValueKey('vertical-table-pan'),
                    transformationController: _transform,
                    constrained: false,
                    minScale: math.min(
                      viewport.width / size.width,
                      viewport.height / size.height,
                    ),
                    maxScale: 5,
                    boundaryMargin: EdgeInsets.symmetric(
                      horizontal: math.max(
                        0,
                        (viewport.width * size.height / viewport.height -
                                size.width) /
                            2,
                      ),
                      vertical: math.max(
                        0,
                        (viewport.height * size.width / viewport.width -
                                size.height) /
                            2,
                      ),
                    ),
                    child: RepaintBoundary(
                      child: CustomPaint(
                        size: size,
                        painter: _TablePainter(widget.material, widget.table),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TablePainter extends CustomPainter {
  const _TablePainter(this.material, this.table);
  final PreparedPage material;
  final VerticalTableView table;

  @override
  void paint(Canvas canvas, Size size) {
    final natural = table.preview.size / table.scale;
    canvas.save();
    canvas.translate(
      (size.width - natural.width) / 2,
      (size.height - natural.height) / 2,
    );
    canvas.scale(1 / table.scale);
    canvas.translate(-table.preview.left, -table.preview.top);
    material.paintVerticalTable(canvas, table.preview);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TablePainter old) =>
      old.material != material || old.table != table;
}
