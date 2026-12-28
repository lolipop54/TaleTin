import 'reader_link_ink.dart';

import 'dart:async';

import 'package:taletin/core/diagnostics/app_errors.dart';

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'table_painter.dart';
import 'reader_text_painter.dart';
import 'block_background_paint.dart';
import '../../../../engine/layout/chapter_paginator.dart';
import '../../../../engine/layout/measured_block.dart'
    show BlockBox, InlineImagePlacement;
import '../../../core/theme/reading_theme.dart';
import 'footnote_popover.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/remote_picture_providers.dart';
import '../../../../app/di/reading_controls_providers.dart';
import '../../../../domain/models/locator.dart' show SelectionRange;
import '../../../../domain/models/book.dart';
import '../../../../domain/services/reader_engine.dart';
import '../../../../domain/repositories/reading_controls_repository.dart';
import '../../../../engine/layout/layout_options.dart';
import '../../../../engine/layout/measured_paragraphs.dart';
import '../../../../engine/layout/scroll_chapter.dart';
import '../../../../engine/selection/scroll_selection.dart';
import '../../../../engine/selection/selection_range.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/book_loading.dart';
import '../view_models/reader_session_view_model.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/reader_view_model.dart';
import '../view_models/reader_source_change.dart';
import '../view_models/scroll_window.dart';
import '../view_models/automatic_reading.dart';
import 'page_information.dart';
import 'reader_information.dart';
import 'book_paper.dart';
import 'book_shadow_paint.dart';
import 'scroll_resources.dart';
import 'remote_picture_view.dart';
import '../../../../core/io/remote_picture.dart';
import 'scroll_cell_sliver.dart';
import 'scroll_text_pictures.dart';
import 'scroll_css_background.dart';
import 'reader_paper_bars.dart';
import 'css_background_paint.dart';
import '../../../../engine/layout/book_background.dart';
import '../../../../core/diagnostics/reader_turn_diagnostics.dart';
import '../../../../core/diagnostics/book_opening_diagnostics.dart';
import '../../../../platform/reading_font_binding.dart';
import 'scroll_selection_layer.dart';
import 'reader_image_viewer.dart';
import 'reader_image_gallery.dart';
import 'reader_display_transition.dart';
import 'paper_scroll_drag.dart';

part 'simplified_automatic_motion.dart';
part 'simplified_scroll_selection.dart';
part 'simplified_scroll_tap.dart';
part 'scroll_text_paint.dart';

class SimplifiedScrollArea extends ConsumerStatefulWidget {
  const SimplifiedScrollArea({
    super.key,
    required this.bookId,
    required this.session,
    required this.settings,
  });
  final String bookId;
  final ReaderSession session;
  final ReaderSettingsState settings;
  @override
  ConsumerState<SimplifiedScrollArea> createState() =>
      SimplifiedScrollAreaState();
}

class SimplifiedScrollAreaState extends ConsumerState<SimplifiedScrollArea>
    with
        SingleTickerProviderStateMixin,
        _SimplifiedAutomaticMotion,
        _SimplifiedScrollSelection,
        _SimplifiedScrollTap {
  @override
  late final ScrollWindow _window;
  @override
  late final ScrollResources _resources;
  final _textPictures = ScrollTextPictures();
  Iterator<int>? _nearbyText;
  bool _textTaskScheduled = false;
  late final _paragraphs = MeasuredParagraphs(
    (caption) => caption
        ? widget.settings.theme.secondary
        : widget.settings.theme.primary,
  );
  final _headerChapter = ValueNotifier<ScrollChapter?>(null);
  VoidCallback? _updatePaperBars;
  BookShadowCache? _shadows;
  Timer? _reportTimer;
  bool _chapterFailed = false;
  bool _completionDrag = false;
  String? _signature;
  int? _jump;
  int _preparation = 0;
  double? _stableHeight;
  late final ReaderSessionNotifier _cachedSession;
  @override
  ReaderSessionNotifier get _session => _cachedSession;
  bool get isReady =>
      _window.isReady && _window.options?.layoutSignature == _signature;

  late final _paperDrag = PaperDragTarget(
    () => mounted && isReady && _window.controller.hasClients
        ? _window.controller.position
        : null,
  );

  PaperDragTarget? paperDragAt(Offset point) {
    if (ReaderDisplayTransition.isCovering(context)) {
      return ReaderDisplayTransition.switchingDisplay(context) ? _paperDrag : null;
    }
    // 补章校正期间仍是同一张纸。先接住留白上的拖动，等列表校正完成后
    // 再由 _paperDrag.resume 兑现净位移。正文仍由列表处理。
    final correcting =
        _window.isCorrectingWindow &&
        _window.options?.layoutSignature == _signature;
    if (!isReady && !correcting) return null;
    final box = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || box.size.contains(box.globalToLocal(point))) return null;
    return _paperDrag;
  }

  Future<void> volumeTurn(bool forward) =>
      scrollBy(forward ? 1 : -1, byPage: true);

  Future<void> scrollBy(double delta, {bool byPage = false}) async {
    if (!isReady || !_window.controller.hasClients || _window.busy) return;
    await _automatic.discard();
    await _session.beginManualReading();
    await _window.maintain();
    await _warmNearby();
    if (!mounted || !isReady || !_window.controller.hasClients) return;
    final position = _window.controller.position;
    _window.controller.jumpTo(
      (position.pixels +
              (byPage ? position.viewportDimension * .85 * delta : delta))
          .clamp(position.minScrollExtent, position.maxScrollExtent),
    );
    _window.report();
  }

  @override
  void initState() {
    super.initState();
    _cachedSession = ref.read(readerSessionProvider(widget.bookId).notifier);
    _resources = ScrollResources(
      (path) => ref
          .read(chapterContentRepositoryProvider)
          .resourceAbsolutePath(
            widget.bookId,
            widget.session.book.contentVersion,
            path,
          ),
      pdfScan: (path) => ref.read(chapterContentRepositoryProvider).pdfScanLoader(
        widget.bookId, widget.session.book.contentVersion, path),
      pictures: () => ref.read(remotePictureLibraryProvider).book(widget.bookId, widget.session.book.contentVersion),
      formulaColor: () => widget.settings.theme.primary,
      bookId: widget.bookId,
      contentVersion: () => widget.session.book.contentVersion,
      readingTheme: () => widget.settings.theme,
      pixelRatio: () => View.of(context).devicePixelRatio,
      paperSize: () => MediaQuery.sizeOf(context),
      onBackdropChanged: (chapter) {
        // 尚未放入窗口的章节会在准备好后一起显示。已显示的纸色到达时立即更新文字。
        if (mounted &&
            _window.entries.any((entry) => identical(entry.layout, chapter))) {
          setState(() {});
        }
      },
    );
    _window = ScrollWindow(
      paragraphs: _paragraphs,
      bookId: widget.bookId,
      version: widget.session.book.contentVersion,
      chapters: widget.session.chapters,
      load: (chapter) => ref
          .read(chapterContentRepositoryProvider)
          .chapterForDisplay(widget.bookId, chapter),
      loadSections: (chapter) => ref
          .read(chapterContentRepositoryProvider)
          .chapterSections(widget.bookId, chapter, widget.session.book.format),
      prepareFonts: ref.read(publicationFontLoaderProvider).prepare,
      onPosition: (content, anchor, token) {
        if (mounted) {
          final entry = _window.visible()?.entry;
          if (_session.reportScrollPosition(
            content,
            anchor,
            jumpToken: token,
            sectionOffset: entry != null && entry.sectioned
                ? entry.textOffset
                : null,
            atEnd:
                _session.confirmsEnd(widget.session) &&
                _window.reachesBookEnd &&
                _window.controller.offset >=
                    _window.controller.position.maxScrollExtent - .5,
          )) {
            _session.completeAnnotationLanding();
          }
        }
      },
      prepareResources: _resources.warm,
      preparePaperHeight: _resources.fullWidthPaperHeight,
      prepareLastPage: (chapter, content, sections, options, token) {
        final book = widget.session.book;
        final request = sections == null
            ? LayoutRequest(
                book: book, bookId: book.id, contentVersion: book.contentVersion,
                chapter: chapter, content: content, options: options,
              )
            : LayoutRequest.sections(
                book: book, bookId: book.id, contentVersion: book.contentVersion,
                chapter: chapter, source: sections, options: options,
              );
        return ref.read(readerEngineProvider).layoutWindow(request, atEnd: true, token: token);
      },
      onError: _loadingFailed,
    );
    _window.addListener(_changed);
    _window.controller.addListener(_scrolled);
    _initAutomatic();
    _initSelection(_contentTap, _contentLongPress, _contentLinkAt);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (_shadows?.pixelRatio != ratio) {
      _shadows?.dispose();
      _textPictures.dispose();
      _shadows = BookShadowCache(ratio);
    }
  }

  void _changed() {
    if (isReady) _paperDrag.resume();
    _nearbyText = null;
    if (isReady) _prepareNearbyText();
    _retainNearby();
    _headerChapter.value = _window.visible()?.entry.layout;
    _updatePaperBars?.call();
    if (mounted) setState(() {});
  }

  void _retainNearby() {
    if (!_window.controller.hasClients || !_window.isReady) return;
    final paths = <String>{};
    var before = 0.0;
    for (final entry in _window.entries) {
      paths.addAll(
        _resources.pathsNear(
          entry.layout,
          _window.controller.offset - before,
          _window.options!.contentHeight,
        ),
      );
      before += entry.layout.height;
    }
    _resources.retain(paths);
  }

  void _scrolled() {
    // 跳转中的位置通知只用于让正文按新坐标布局。落位后由窗口统一回报和补章。
    if (_window.isLanding) return;
    _updatePaperBars?.call();
    // 页眉墨色只取决于页首所在章的纸色。章内移动不需要逐帧重建信息栏。
    final chapter = _window.visible()?.entry.layout;
    final previous = _headerChapter.value;
    _headerChapter.value = chapter;
    if (!identical(previous, chapter) &&
        widget.session.book.format == BookFormat.pdf &&
        (previous?.content.pdfScanImage != null) !=
            (chapter?.content.pdfScanImage != null)) {
      setState(() {});
    }
    _reportTimer ??= Timer(const Duration(milliseconds: 250), () {
      _reportTimer = null;
      if (!mounted) return;
      _window.report();
      _retainNearby();
      unawaited(_warmNearby());
    });
    if (!_chapterFailed) {
      unawaited(_window.maintain().catchError(_loadingFailed));
    }
  }

  Future<void> _warmNearby() async {
    if (!_window.controller.hasClients || !_window.isReady) return;
    var before = 0.0;
    final jobs = <Future<void>>[];
    // 一屏可能包含几章，下一章的图片进入屏幕前也必须准备。
    for (final entry in _window.entries) {
      jobs.add(
        _resources.warm(
          entry.layout,
          _window.controller.offset - before,
          _window.options!.contentHeight,
        ),
      );
      before += entry.layout.height;
    }
    await Future.wait(jobs);
    // 图片自己的画笔监听 ScrollResources；没有新章节时无需重建整个列表。
  }

  void _loadingFailed(Object error, StackTrace stack) {
    if (!mounted) return;
    if (isSourceChange(error)) {
      ref
          .read(readerSourceChangeProvider(widget.bookId).notifier)
          .markChanged();
      return;
    }
    _chapterFailed = true;
    AppErrors.report(error, stack, operation: '滚动章节读取失败');
    _automatic.finish('章节读取失败，已暂停；可再次开始重试');
  }

  @override
  void dispose() {
    final binding = WidgetsBinding.instance;
    if (binding is ReadingFontBinding) {
      binding.setReaderMoving(this, false, closing: true);
    }
    _disposeAutomatic();
    _paperDrag.cancel();
    _reportTimer?.cancel();
    _window.removeListener(_changed);
    _window.dispose();
    _paragraphs.dispose();
    _headerChapter.dispose();
    _resources.dispose();
    _textPictures.dispose();
    _shadows?.dispose();
    super.dispose();
  }

  void _prepare(LayoutOptions options) {
    if (_window.updateChapters(widget.session.chapters)) _signature = null;
    final jump = widget.session.scrollJump;
    if (_signature == options.layoutSignature && _jump == jump?.token) return;
    _paperDrag.cancel();
    final requested = _jump != jump?.token;
    _chapterFailed = false;
    _signature = options.layoutSignature;
    _jump = jump?.token;
    final preparation = ++_preparation;
    final anchor = requested
        ? jump?.locator ?? _session.scrollOpeningAnchor
        : _session.scrollOpeningAnchor;
    final index = anchor == null
        ? widget.session.chapterIndex
        : widget.session.chapters.indexWhere((c) => c.id == anchor.chapterId);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || preparation != _preparation) return;
      await _session.setScrolling(true);
      try {
        await BookOpeningDiagnostics.measure(
          widget.bookId,
          'reader.layout_scroll',
          () => _window.open(
            index,
            options,
            anchor,
            jumpToken: jump?.token,
            chapterOpening: requested && jump?.chapterOpening == true,
            animated: jump != null && _session.speechScrollToken == jump.token,
          ),
        );
      } on Object catch (error, stack) {
        AppErrors.report(error, stack, operation: '滚动正文准备失败', notify: mounted);
        if (mounted) {
          if (isSourceChange(error)) {
            ref
                .read(readerSourceChangeProvider(widget.bookId).notifier)
                .markChanged();
            return;
          }
          ref.read(readerProvider.notifier).showNotice('正文准备失败：$error');
        }
      }
    });
  }

  ScrollCellSliver? _body;
  (List<double>, double, double, ReadingTheme, BookShadowCache?, int)? _bodyInputs;

  ScrollCellSliver _bodySliver(LayoutOptions geometry) {
    // 阅读位置、时钟会触发外层重建。只有正文的尺寸、画法或章节窗口变化才更新段落。
    final inputs = (
      _window.cellOffsets,
      geometry.paperInset.dx,
      geometry.rightPaperInset,
      widget.settings.theme,
      _shadows,
      _resources.backdropRevision,
    );
    if (_bodyInputs == inputs) return _body!;
    _bodyInputs = inputs;
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepareNearbyText());
    return _body = ScrollCellSliver(
      offsets: _window.cellOffsets,
      delegate: _ScrollCellsDelegate(
        (context, i) {
          final entry = _window.cellAt(i);
          final cell = entry.cell;
          final painter = _textPainter(entry.entry.layout, cell);
          final options = painter.options;
          final theme = widget.settings.theme;
          final left = options.paperInset.dx;
          final text = Padding(
            padding: EdgeInsets.only(left: left, right: options.rightPaperInset),
            child: CustomPaint(painter: painter),
          );
          final images = cell.positionedImages(options.contentWidth).toList();
          final inline = cell.positionedInlineImages.toList();
          if (images.isEmpty && inline.isEmpty) {
            return KeyedSubtree(key: _window.keyAt(i), child: text);
          }
          return ClipRect(
            key: _window.keyAt(i),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(child: text),
                for (final (:block, :rect) in images)
                  Positioned.fromRect(
                    rect: rect.translate(left, 0),
                    child: CustomPaint(
                      painter: block.box == null
                          ? null
                          : _ImageBoxPainter(
                              block.box!,
                              theme,
                              _resources.backgroundInfo,
                              _shadows!.paint,
                            ),
                      child: _resources.view(
                        block.resourcePath!,
                        rect.size,
                        theme.secondary,
                        block.alt,
                        block.imageFit,
                      ),
                    ),
                  ),
                for (final visual in inline)
                  Positioned.fromRect(
                    rect: visual.rect.translate(left, 0),
                    child: _resources.view(
                      visual.image.resourcePath,
                      visual.rect.size,
                      cell.table.isEmpty ? theme.secondary : theme.primary,
                      visual.image.alt,
                      visual.image.imageFit,
                    ),
                  ),
              ],
            ),
          );
        },
        count: _window.cellCount,
        height: _window.height,
        findIndex: _window.indexOfKey,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final settings = widget.settings.settings;
      final info = readerInformation(
        context,
        ref,
        widget.session,
        settings,
        widget.settings.theme,
        widget.session.chapterIndex,
        widget.session.chapterProgress,
      );
      if (MediaQuery.viewInsetsOf(context).bottom == 0) {
        _stableHeight = box.maxHeight;
      }
      final height = _stableHeight ?? box.maxHeight;
      final width = math.min(
        box.maxWidth,
        settings.landscape ? box.maxWidth : GtSize.readingMaxWidth,
      );
      final margins = settings.pageMargins;
      final leftInset =
          (box.maxWidth - width) / 2 +
          margins.left +
          (settings.bookEdges ? bookEdgeWidth : 0);
      final paper = readingPaperBounds(box.biggest, edges: settings.bookEdges);
      final pdf = widget.session.book.format == BookFormat.pdf;
      final options = LayoutOptions(
        cssDark: widget.settings.theme.isNight,
        settings: settings,
        paperInset: Offset(leftInset, pdf ? margins.top : 0),
        paperBottomInset: pdf ? margins.bottom : null,
        scrollPaperHeight: height,
        scrollContentTop: info.top + margins.top,
        paperRightInset: settings.bookEdges || margins.left != margins.right
            ? leftInset -
                  margins.left +
                  margins.right -
                  (box.maxWidth - paper.right)
            : null,
        contentSize: Size(
          math.max(
            1,
            width -
                margins.left -
                margins.right -
                (settings.bookEdges ? 2 * bookEdgeWidth : 0),
          ),
          math.max(
            1,
            height - info.top - info.bottom - margins.top - margins.bottom,
          ),
        ),
        textScaler: MediaQuery.textScalerOf(context),
        // 只有 TXT 补章题和短横线；EPUB／MOBI／AZW3 按原书内容与样式排。
        insertChapterTitle: widget.session.book.format == BookFormat.txt,
      );
      _prepare(options);
      final visible = _window.options;
      if (visible == null) return const Center(child: BookLoading());
      // 只在实际显示扫描页时放开上下正文边距。混排书共用同一滚动列表，
      // 相邻文字页按原来的正文尺寸准备，切到文字页时恢复固定留白。
      final scan = pdf &&
          (_window.visible()?.entry.layout.content ?? widget.session.content)
                  ?.pdfScanImage != null;
      final top =
          info.top + (scan ? 0 : visible.settings.pageMargins.top);
      final bottom =
          info.bottom + (scan ? 0 : visible.settings.pageMargins.bottom);
      final edges = visible.settings.bookEdges;
      final visiblePaper = readingPaperBounds(box.biggest, edges: edges);
      final hasChapterPaper = _window.entries.any(
        (entry) =>
            chapterBackground(entry.layout.content, _window.options!) != null,
      );
      final theme = widget.settings.theme;
      final barCache = PaperBarScope.of(context);
      final chapterPaper = hasChapterPaper
          ? ScrollCssBackgroundPainter(_window, _resources, theme)
          : null;
      final fallbackBars =
          theme.texture?.barBands?.colors(theme.background, height) ??
          (top: theme.background, bottom: theme.background);
      _updatePaperBars = barCache == null
          ? null
          : () => barCache.show(
              chapterPaper?.paperBars(box.biggest, fallbackBars) ?? fallbackBars,
            );
      _updatePaperBars?.call();
      return Stack(
        children: [
          Positioned.fill(
            right: box.maxWidth - visiblePaper.right,
            child: CustomPaint(
              painter: ReadingBackgroundPainter(
                widget.settings.theme.background,
                widget.settings.theme.texture?.image,
              ),
            ),
          ),
          if (chapterPaper != null)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: chapterPaper,
                  ),
                ),
              ),
            ),
          Positioned.fill(
            // 前面会按章节插入或移除背景层。让正文列表在 Stack 中保持同一实例，
            // 否则交接的一帧会有两个 ScrollPosition 同时挂在同一个控制器上。
            key: const ValueKey('scroll-viewport'),
            top: top,
            bottom: bottom,
            left: visible.paperInset.dx,
            right: box.maxWidth - visible.contentWidth - visible.paperInset.dx,
            child: NotificationListener<ScrollNotification>(
              onNotification: (event) {
                final binding = WidgetsBinding.instance;
                if (event.depth == 0 &&
                    binding is ReadingFontBinding &&
                    (event is ScrollStartNotification ||
                        event is ScrollEndNotification)) {
                  binding.setReaderMoving(
                    this,
                    event is ScrollStartNotification,
                  );
                }
                if (event is ScrollStartNotification) _nearbyText = null;
                if (event is ScrollStartNotification &&
                    event.dragDetails != null) {
                  _completionDrag = true;
                  unawaited(_session.beginManualReading());
                }
                if (event is ScrollEndNotification && !_autoTicker.isActive) {
                  if (_completionDrag && _window.isReady &&
                      _window.reachesBookEnd &&
                      event.metrics.extentAfter < 1) {
                    if (_session.confirmsEnd(widget.session)) {
                      ref.read(readerProvider.notifier).showNotice('已到全书末尾');
                    } else {
                      _session.retryScan();
                    }
                  }
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _prepareNearbyText(),
                  );
                  _completionDrag = false;
                  _window.report();
                  unawaited(_session.persist());
                }
                return false;
              },
              child: ClipRect(
                clipper: _PaperWidthClip(visible),
                child: ReaderLinkPress(
                  bookId: widget.bookId,
                  hit: (point) {
                    final model = _selectionModel();
                    return model == null
                        ? null
                        : readerLinkAtScrollPoint(model, point)?.link;
                  },
                  child: ScrollSelectionLayer(
                    key: _scrollViewportKey,
                    bookId: widget.bookId,
                    backend: _selectionBackend,
                    theme: widget.settings.theme,
                    enableDictionary: true,
                    // 列表的绘制层按整张纸分配宽度，否则各段的绘制缓存会截掉伸进边距的图。
                    // 选文和命中仍以正文栏左边为原点，列表向左移回纸边。
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: visible.paperWidth,
                      maxWidth: visible.paperWidth,
                      child: Transform.translate(
                        offset: Offset(-visible.paperInset.dx, 0),
                        child: CustomScrollView(
                          key: const ValueKey('continuous-text'),
                          // 仍由手势竞争区分点按、长按；确认纵向拖动时立即兑现已移动的距离。
                          dragStartBehavior: DragStartBehavior.down,
                          clipBehavior: Clip.none,
                          controller: _window.controller,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                          slivers: [_bodySliver(visible)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (edges)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(child: CustomPaint(
                  painter: ScrollBookEdgePainter(theme, chapterPaper),
                )),
              ),
            ),
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: ListenableBuilder(
                  listenable: hasChapterPaper
                      ? Listenable.merge([_headerChapter, _resources])
                      : kAlwaysDismissedAnimation,
                  builder: (_, _) => CustomPaint(
                    painter: ScrollInformationPainter(
                      scrollInformation(
                        info,
                        _window,
                        _resources,
                        widget.settings.theme,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// 行高已经测好，告诉列表真实总高度，避免临近书末时用平均行高估算并回弹。
class _ScrollCellsDelegate extends SliverChildBuilderDelegate {
  _ScrollCellsDelegate(
    super.builder, {
    required int count,
    required this.height,
    required ChildIndexGetter findIndex,
  }) : super(childCount: count, findChildIndexCallback: findIndex);
  final double height;
  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => height;
}

/// 滚动仍按正文宽度断行，绘制可以进入左右纸边；纵向按视口或当前图片切片裁剪。
class _PaperWidthClip extends CustomClipper<Rect> {
  _PaperWidthClip(LayoutOptions options)
    : left = options.paperInset.dx,
      right = options.rightPaperInset;
  final double left, right;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-left, 0, size.width + right, size.height);
  @override
  bool shouldReclip(_PaperWidthClip old) => old.left != left || old.right != right;
}

class _ImageBoxPainter extends CustomPainter {
  const _ImageBoxPainter(this.box, this.theme, this.images, this.paintShadows);
  final BlockBox box;
  final ReadingTheme theme;
  final BookImageLookup images;
  final BookShadowPainter paintShadows;
  @override
  void paint(Canvas canvas, Size size) => paintImageBox(
    canvas,
    Offset.zero & size,
    box,
    theme,
    images: images,
    paintShadows: paintShadows,
  );
  @override
  bool shouldRepaint(_ImageBoxPainter old) =>
      old.box != box ||
      old.theme != theme ||
      old.images != images ||
      old.paintShadows != paintShadows;
}

class ScrollInformationPainter extends CustomPainter {
  ScrollInformationPainter(this.info);
  final PageInformation info;
  @override
  void paint(Canvas canvas, Size size) => info.paint(canvas, size);
  @override
  bool shouldRepaint(ScrollInformationPainter old) =>
      info.paintingKey != old.info.paintingKey;
}
