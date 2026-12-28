import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/reading_controls_providers.dart';
import '../../../../domain/repositories/reading_controls_repository.dart';
import '../view_models/reader_view_model.dart';
import 'reader_image_gallery.dart' show PictureGalleryOpener;
import '../../../../domain/models/book_document.dart';
import '../../../../domain/models/locator.dart';
import '../view_models/automatic_reading.dart';
import '../view_models/reader_session_view_model.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/reader_source_change.dart';
import 'page_information.dart';
import 'picture_strip.dart';
import 'picture_raster.dart';
import 'picture_zoom.dart';
import 'reader_information.dart';

part 'picture_scroll_painter.dart';

/// 只让滚动控件管理手势和惯性。图片按视口绘制，超长条漫不会创建同样高度的图层。
class PictureScrollArea extends ConsumerStatefulWidget {
  const PictureScrollArea({
    super.key,
    required this.session,
    required this.viewport,
    required this.settings,
  });
  final ReaderSession session;
  final PictureScrollViewport viewport;
  final ReaderSettingsState settings;
  @override
  ConsumerState<PictureScrollArea> createState() => PictureScrollAreaState();
}

typedef _Tile = ({ui.Image? image, ChapterContent content});
typedef _Visible = ({
  ui.Image? image,
  Rect rect,
  Rect? source,
  String chapterId,
});

class PictureScrollAreaState extends ConsumerState<PictureScrollArea>
    with SingleTickerProviderStateMixin {
  String get id => widget.session.book.id;
  late final _reader = ref.read(readerSessionProvider(id).notifier);
  late final _auto = ref.read(automaticReadingProvider(id).notifier);
  late final AutomaticScrollBackend _backend;
  late final Ticker _ticker;
  final _clock = FrameScrollDistance();
  double _speed = 24, _ratio = 1;
  bool _pinching = false;
  int? _zoomFrame;
  int? _gesturePixels;
  final _viewportKey = GlobalKey();
  bool _zoomPending = false;
  bool get zoomPending => _zoomPending;
  double? _pendingY;
  double get _left => widget.viewport.left * _size.width;
  final _controller = ScrollController(keepScrollOffset: false);
  final _frame = ValueNotifier<List<_Visible>>([]);
  @visibleForTesting
  Rect get displayedBand => _frame.value.first.rect;

  final _gallery = PictureGalleryOpener();
  final _tiles = <PictureBand, _Tile>{};
  StreamSubscription<int>? _upgrades;
  final _retired = <ui.Image>{};
  final _files = <int, (ChapterContent, String)>{};
  PictureStrip? _strip;
  bool _reflowFailed = false;
  ({int page, ImageSide side})? _rememberedSide;
  Size _size = Size.zero;
  int? _token;
  final _pending = <PictureBand>{};
  bool _moving = false, _ready = false, _save = false;
  int _revision = 0;
  Timer? _reportTimer;
  bool get isReady => _ready && _token == widget.session.scrollJump?.token;
  double get _end => math.max(0.0, _strip!.height - _size.height);
  double get _y => _controller.offset.clamp(0.0, _end);

  @override
  void initState() {
    super.initState();
    _controller.addListener(_refresh);
    if (widget.settings.pictures!.index.incomplete) {
      _upgrades = widget.settings.pictures!.index.upgraded.listen((page) {
        if (!mounted) return;
        _files.remove(page);
        _tiles.removeWhere((band, tile) {
          if (band.page != page) return false;
          if (tile.image case final image?) _retired.add(image);
          return true;
        });
        _refresh();
      });
    }
    _ticker = createTicker((elapsed) {
      final delta = _clock.next(
        elapsed,
        _speed,
        waiting: !isReady || !_controller.hasClients,
      );
      if (delta == 0) {
        _auto.reportAdvancing(false);
        return;
      }
      final y = math.min(_y + delta, _end);
      _auto.reportAdvancing(y > _y);
      _controller.jumpTo(y);
      if (y >= _end) _auto.finish('已到全书末尾');
    });
    _backend = AutomaticScrollBackend(
      ready: () => isReady && _controller.hasClients && !_pinching,
      start: (speed) async {
        _speed = speed;
        _clock.reset();
        if (!_ticker.isActive) _ticker.start();
      },
      stop: () async {
        _ticker.stop();
        _clock.reset();
        if (_controller.hasClients && _ready) _report();
      },
      speed: (speed) => _speed = speed,
    );
    _auto.attach(_backend);
  }

  @override
  void dispose() {
    if (_zoomFrame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
    }
    _reportTimer?.cancel();
    _upgrades?.cancel();
    for (final image in _retired) {
      image.dispose();
    }
    _auto.detach(_backend);
    _ticker.dispose();
    _controller.dispose();
    _frame.dispose();
    for (final tile in _tiles.values) {
      tile.image?.dispose();
    }
    super.dispose();
  }

  Future<void> volumeTurn(bool forward) =>
      scrollBy(_size.height * (forward ? 0.9 : -0.9));
  Future<void> scrollBy(double delta) async {
    if (!_controller.hasClients || _pinching || _moving) return;
    await _auto.discard();
    await _reader.beginManualReading();
    if (!mounted || !_controller.hasClients) return;
    _controller.jumpTo((_y + delta).clamp(0.0, _end));
  }

  void _configure(Size size) {
    final reading = widget.settings.pictures!;
    final jump = widget.session.scrollJump;
    final width = size.width * widget.viewport.scale;
    final changed =
        _strip?.width != width ||
        _strip?.gap != reading.options.gap ||
        _strip?.reading != reading ||
        _reflowFailed;
    final requested = _strip == null || _token != jump?.token;
    if (!changed && !requested && _size == size) return;
    final old = _strip;
    final last = old != null && _controller.hasClients
        ? old.position(_pendingY ?? _y)
        : null;
    if (changed) {
      _strip = old != null && old.reading == reading && !_reflowFailed
          ? old.resized(width)
          : PictureStrip(
              reading.index,
              width,
              reading.options.gap,
              reading: reading,
            );
      _reflowFailed = false;
    }
    final point = requested
        ? jump?.locator ?? _reader.scrollOpeningAnchor
        : null;
    final page =
        reading.index.byId[point?.chapterId] ??
        (!requested && last != null
            ? old!.original(last.page)
            : widget.session.chapterIndex);
    final side = requested
        ? point?.imageSide
        : (last == null ? null : old!.crop(last.page).side) ??
              (_rememberedSide?.page == page ? _rememberedSide?.side : null);
    _rememberedSide = side == null ? null : (page: page, side: side);
    final slot = _strip!.slotFor(page, side);
    final fraction = point?.imageY ?? (requested ? 0.0 : last?.fraction ?? 0.0);
    if (requested || _size != size) {
      _pinching = false;
      _gesturePixels = null;
    }
    _size = size;
    final offset = _strip!.offset(slot, fraction).clamp(0.0, _end);
    _token = jump?.token;
    _zoomPending = false;
    _save = requested && jump != null;
    _moveAfterLayout(offset);
  }

  // 一帧内可收到两根手指的多次移动。基于最新目标继续换算，
  // 等列表更新高度后只落最后一次位置，不把中间坐标当作阅读进度。
  void _moveAfterLayout(double offset) {
    _moving = true;
    _ready = false;
    _pendingY = offset;
    final revision = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision || !_controller.hasClients) return;
      // 预览变清晰或下方图片更新尺寸时，保持正在进行的拖动和惯性。
      if (!widget.settings.pictures!.index.incomplete ||
          (_controller.offset - offset).abs() > .5) {
        _controller.jumpTo(offset);
      }
      _pendingY = null;
      _moving = false;
      _refresh();
    });
  }

  void zoomFromWheel(double delta, Offset position) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || _pinching || (!isReady && !zoomPending)) return;
    final focus = box.globalToLocal(position);
    if (!(Offset.zero & box.size).contains(focus)) return;
    final scale = PictureScrollViewport.limit(
      widget.viewport.scale * (delta < 0 ? 1.25 : .8),
    );
    if (scale == widget.viewport.scale) return;
    _cancelMotion();
    _zoom(scale, focus, focus);
  }

  void _cancelMotion() {
    if (_controller.hasClients &&
        _controller.position.isScrollingNotifier.value) {
      _controller.jumpTo(_controller.offset);
    }
    unawaited(_auto.discard());
  }

  void _zoom(double scale, Offset from, Offset to) {
    if (!_controller.hasClients ||
        _strip == null ||
        _token != widget.session.scrollJump?.token) {
      return;
    }
    final old = _strip!;
    final w = _size.width;
    final target = old.resized(w * scale);
    final u = ((from.dx - _left) / old.width).clamp(0.0, 1.0);
    final left = scale <= 1
        ? (w - target.width) / 2
        : (to.dx - u * target.width).clamp(w - target.width, 0.0);
    final current = _pendingY ?? _y;
    final top = old.remap(current + from.dy, target) - to.dy;
    final y = top
        .clamp(0.0, math.max(0.0, target.height - _size.height))
        .toDouble();
    widget.viewport.left = left / w;
    if (scale == widget.viewport.scale && (y - current).abs() < .001) {
      _refresh();
      return;
    }
    // 触摸期间绘制只依赖目标视口，不让滚动布局和解码阻塞两指移动。
    // 两指按下但还没有移动时不为切换物理效果重画一张静止图。
    // 首次实际缩放与滚动锁定一起交给绘制，后续移动只更新预览。
    final starting = _pinching && _pendingY == null;
    widget.viewport.scale = scale;
    _strip = target;
    _pendingY = y;
    _zoomPending = true;
    _ready = false;
    if (!_pinching) {
      _preview();
      setState(() => _moveAfterLayout(y));
      return;
    }
    // 同一帧两根手指的坐标分别到达。只绘制合并后的最终位置。
    _zoomFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _zoomFrame = null;
      if (!mounted || !_pinching || !_zoomPending) return;
      if (starting) setState(() {});
      _preview();
    });
  }

  void _pinch(bool active) {
    _pinching = active;
    if (active) {
      _gesturePixels = _strip!.rasterWidth(_size.width, _size.height, _ratio);
      return;
    }
    _gesturePixels = null;
    if (_zoomFrame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
      _zoomFrame = null;
    }
    final y = _pendingY;
    if (_zoomPending && y != null) {
      _preview();
      setState(() => _moveAfterLayout(y));
    }
  }

  // 旧图也按新倍率、焦点和原图行来画。前后预读的页同样参与，页间距不缩放。
  void _preview() {
    final y = _pendingY ?? _y;
    final strip = _strip!;
    final h = _size.height;
    final view = Offset.zero & _size;
    final visible = <_Visible>[];
    for (final entry in _tiles.entries) {
      _placeVisible(entry.key, entry.value, y, view, visible);
    }
    if (visible.isNotEmpty && !listEquals(_frame.value, visible)) {
      _frame.value = visible;
    }
    // 长按双指平移也限制缓存，释放范围外的旧分块。
    if (_tiles.length > 16 && visible.isNotEmpty) {
      _tiles.removeWhere((band, tile) {
        if (_placeVisible(
          band,
          tile,
          y,
          Rect.fromLTRB(0, -h, _size.width, 2 * h),
        )) {
          return false;
        }
        tile.image?.dispose();
        return true;
      });
      _files.removeWhere((page, _) => !_tiles.keys.any((b) => b.page == page));
    }
    if (!_pinching ||
        strip.outdated ||
        _pending.isNotEmpty ||
        _gesturePixels == null) {
      return;
    }
    // 放大时不追着倍率解码。缩小时只为新露出的区域补图。
    final pixels = math.min(
      _gesturePixels!,
      strip.rasterWidth(_size.width, h, _ratio),
    );
    for (final band in strip.bands(y, y + h, pixels / strip.width)) {
      if (_tiles.containsKey(band) ||
          _tiles.keys.any(
            (b) =>
                b.page == band.page &&
                b.top <= band.top &&
                b.bottom >= band.bottom,
          )) {
        continue;
      }
      _load(band);
      break;
    }
  }

  Future<_Tile?> _read(PictureBand band) async {
    final repo = ref.read(chapterContentRepositoryProvider);
    final chapter = widget.session.chapters[band.page];
    final page = _strip!.index.pages[band.page];
    var file = _files[band.page];
    if (file == null) {
      final content = await repo.chapterForDisplay(id, chapter);
      if (!mounted || page.damaged) return (content: content, image: null);
      final path = repo.resourceAbsolutePath(
        id,
        widget.session.book.contentVersion,
        content.blocks.first.resourcePath!,
      );
      file = _files[band.page] = (content, path);
    }
    // 读网络时宽高可能从估算值变为真实尺寸，先重新计算范围再解码。
    if (_strip!.outdated) return null;
    final (content, path) = file;
    try {
      final raster = PictureRaster(
        path,
        Size(band.width.toDouble(), band.height.toDouble()),
      );
      final image = await raster.band(
        band.top,
        band.bottom,
        page.height,
        band.width,
        band.height,
      );
      return (image: image, content: content);
    } on Object {
      // 坏页保留原位置，仍可继续滚动到下一张。
      _files.remove(band.page);
      return (image: null, content: content);
    }
  }

  /// 每次读完都按最新视口重新挑下一块。当前帧齐全后才预取前后一屏。
  void _refresh() {
    if (!mounted || _moving || _strip == null || !_controller.hasClients) {
      return;
    }
    if (_pinching && _zoomPending) {
      _preview();
      return;
    }
    final strip = _strip!;
    if (strip.outdated && !_pinching) {
      // 沿用上一帧原图序号和页内位置，重新计算每个分块对应的原图行。
      if (!_reflowFailed) setState(() => _reflowFailed = true);
      return;
    }
    final y = _y, h = _size.height;
    final ratio = strip.rasterWidth(_size.width, h, _ratio) / strip.width;
    final visible = strip.bands(y, y + h, ratio).toSet();
    final needed = {...visible};
    var budget = 16000000;
    for (final band in visible) {
      budget -= band.width * band.height;
    }
    for (final band
        in strip
            .bands(y + h, y + 2 * h, ratio)
            .followedBy(strip.bands(math.max(0.0, y - h), y, ratio))) {
      if (needed.contains(band)) continue;
      final pixels = band.width * band.height;
      if (pixels > budget) continue;
      needed.add(band);
      budget -= pixels;
    }
    // 双指缩小时会露出更远的页。空闲时用剩下的预算准备少量小图，
    // 已经有完整页的地方不再读；清晰图仍然排在这些小图之前。
    if (widget.viewport.scale > .25 && budget > 0) {
      final small = math.min(320.0, _size.width * _ratio / 4);
      final distance = math.min(4.0, widget.viewport.scale * 2) * h;
      final full = <int>{
        for (final b in needed)
          if (b.top == 0 && b.bottom == strip.index.pages[b.page].height)
            b.page,
      };
      for (final band in strip.bands(
        math.max(0, y - distance),
        y + h + distance,
        small / strip.width,
      )) {
        if (full.contains(band.page) ||
            needed.contains(band) ||
            needed.any((b) => b.page == band.page && b.width > band.width)) {
          continue;
        }
        if (band.width * band.height > budget) break;
        needed.add(band);
        budget -= band.width * band.height;
      }
    }
    // 甩动时旧请求可能晚到。上一屏仍由绘制层持有，丢弃其余所有过期结果。
    if (!_ready) {
      _tiles.removeWhere((band, tile) {
        if (needed.contains(band) ||
            _frame.value.any(
              (v) => v.image != null && identical(v.image, tile.image),
            )) {
          return false;
        }
        tile.image?.dispose();
        return true;
      });
      _files.removeWhere((p, _) => !needed.any((b) => b.page == p));
    }
    final complete = visible.isNotEmpty && visible.every(_tiles.containsKey);
    final incomplete = strip.index.incomplete;
    // 顶部图片可见时就跟随手势更新位置，不让屏幕底部未到的照片卡住整屏。
    // 跳到尚无内容的位置时继续保留上一帧，等目标图片到达再报告进度。
    final canScroll =
        incomplete &&
        visible.isNotEmpty &&
        _tiles.containsKey(visible.first) &&
        !_zoomPending;
    if (complete || canScroll) {
      final opening = !_ready && !zoomPending;
      final zoomed = _zoomPending;
      _zoomPending = false;
      _ready = true;
      // 预读完成时可见内容通常没有变，不要再提交一次同样的画面。
      final next = <_Visible>[];
      for (final band in visible) {
        if (!_tiles.containsKey(band)) break;
        _placeVisible(band, _tiles[band]!, y, Offset.zero & _size, next);
      }
      final changed = !listEquals(_frame.value, next);
      if (changed) _frame.value = next;
      _files.removeWhere((p, _) => !needed.any((b) => b.page == p));
      final released = _retired.toList();
      _retired.clear();
      _tiles.removeWhere((band, tile) {
        if (needed.contains(band)) return false;
        if (tile.image case final image?) released.add(image);
        return true;
      });
      if (released.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final i in released) {
            i.dispose();
          }
        });
      }
      if (opening || _save) {
        _report();
      } else if (changed || zoomed) {
        _reportTimer ??= Timer(const Duration(milliseconds: 120), () {
          _reportTimer = null;
          if (mounted && isReady) _report();
        });
      }
    } else if (!incomplete || _frame.value.isEmpty) {
      _ready = false;
    }
    // 当前视口优先，慢的旧分块不能串行挡住跳转后的新图片。
    final limit = incomplete && !complete ? 3 : 1;
    for (final band in complete ? needed : visible) {
      if (_pending.length >= limit) break;
      if (!_tiles.containsKey(band) && !_pending.contains(band)) _load(band);
    }
  }

  void _acceptTile(PictureBand band, _Tile tile) {
    _tiles[band] = tile;
    final strip = _strip!;
    if (tile.image == null &&
        strip.crop(strip.slotFor(band.page)).side != null &&
        strip.index.failed.add(band.page)) {
      // 头可读但像素损坏。重算一次滚动高度，坏页只保留一个位置。
      setState(() {
        _ready = false;
        _reflowFailed = true;
      });
      return;
    }
    _refresh();
  }

  void _load(PictureBand missing) {
    if (!_pending.add(missing)) return;
    _read(missing).then(
      (tile) {
        if (!mounted) {
          tile?.image?.dispose();
          return;
        }
        _pending.remove(missing);
        if (tile == null) {
          _refresh();
          return;
        }
        _acceptTile(missing, tile);
      },
      onError: (Object error, StackTrace stack) {
        if (!mounted) return;
        _pending.remove(missing);
        if (isSourceChange(error)) {
          ref.read(readerSourceChangeProvider(id).notifier).markChanged();
          return;
        }
        _acceptTile(missing, (
          image: null,
          content: ChapterContent(
            chapterId: widget.session.chapters[missing.page].id,
            blocks: const [],
          ),
        ));
      },
    );
  }

  void _report() {
    if (_pinching || !_ready || _moving || !_controller.hasClients) return;
    final strip = _strip!;
    final pos = strip.position(_y);
    final slot = pos.fraction == 1 && pos.page + 1 < strip.length
        ? pos.page + 1
        : pos.page;
    final page = strip.original(slot);
    final side = strip.crop(slot).side;
    if (side != null) _rememberedSide = (page: page, side: side);
    if (_rememberedSide?.page != page) _rememberedSide = null;
    final tile = _tiles.entries
        .where((e) => e.key.page == page)
        .firstOrNull
        ?.value;
    if (tile == null) return;
    final block = tile.content.blocks.firstOrNull;
    final accepted = _reader.reportScrollPosition(
      tile.content,
      Locator(
        bookId: id,
        contentVersion: widget.session.book.contentVersion,
        chapterId: tile.content.chapterId,
        blockId: block?.id ?? 'b0',
        utf16Offset: 0,
        imageY: slot == pos.page ? pos.fraction : 0,
        imageSide: _rememberedSide?.side,
        imageResource: block?.resourcePath,
      ),
      pictureOrdinal: page,
      jumpToken: _token,
      atEnd: _y >= _end - .5,
    );
    if (accepted) {
      _reader.completeAnnotationLanding();
      if (_save) {
        _save = false;
        unawaited(_reader.persist());
      }
    }
  }

  void _picturePress(Offset point, {required bool hold}) {
    if (_auto.consumePauseTap()) return;
    if (ref.read(readerProvider).controlsVisible) {
      if (!hold) _auto.centerTap();
      return;
    }
    if (!isReady || _moving || _pinching) {
      if (!hold && !_pinching) {
        _auto.centerTap();
      }
      return;
    }
    final view =
        hold ||
        (ref.read(archiveImageViewingGestureProvider) ==
                ImageViewingGesture.tap &&
            !PictureGalleryOpener.reserveTap(point, _size, paged: false));
    if (view) {
      // 使用真正上屏的分块命中，同屏多张图、图间空隙和长图下半部都按当前帧判断。
      for (final tile in _frame.value) {
        if (tile.image == null || !tile.rect.contains(point)) continue;
        _gallery.open(
          context,
          ref,
          widget.settings.pictures!,
          id,
          tile.chapterId,
          (target) =>
              mounted &&
              isReady &&
              _frame.value.any(
                (v) =>
                    v.chapterId == target.chapterId &&
                    v.rect.overlaps(Offset.zero & _size),
              ),
        );
        return;
      }
    }
    if (!hold) _auto.centerTap();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final settings = widget.settings;
    final info = readerInformation(
      context,
      ref,
      s,
      settings.settings,
      settings.theme,
      s.chapterIndex,
      s.chapterProgress,
      imageSide: s.pictureSide,
    );
    _ratio = MediaQuery.devicePixelRatioOf(context);
    return ColoredBox(
      color: settings.theme.background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            top: info.top,
            bottom: info.bottom,
            child: LayoutBuilder(
              key: _viewportKey,
              builder: (context, box) {
                if (box.maxWidth <= 0 || box.maxHeight <= 0) {
                  return const SizedBox.shrink();
                }
                _configure(box.biggest);
                return PictureZoom(
                  key: ValueKey((_token, _size)),
                  cancelMotion: _cancelMotion,
                  scrollViewport: widget.viewport,
                  onScrollZoom: _zoom,
                  onPinch: _pinch,
                  onImageHold:
                      ref.watch(archiveImageViewingGestureProvider) ==
                          ImageViewingGesture.longPress
                      ? (position) => _picturePress(position, hold: true)
                      : null,
                  child: GestureDetector(
                    onTapUp: (e) => _picturePress(e.localPosition, hold: false),
                    behavior: HitTestBehavior.opaque,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RepaintBoundary(
                          child: CustomPaint(
                            painter: _BandPainter(
                              _frame,
                              settings.theme.secondary,
                            ),
                          ),
                        ),
                        NotificationListener<ScrollNotification>(
                          onNotification: (event) {
                            if (event is ScrollStartNotification &&
                                event.dragDetails != null) {
                              unawaited(_reader.beginManualReading());
                            }
                            if (event is ScrollEndNotification &&
                                !_ticker.isActive &&
                                !_moving) {
                              _save = true;
                              scheduleMicrotask(() {
                                if (mounted) _report();
                              });
                            }
                            return false;
                          },
                          child: ScrollConfiguration(
                            behavior: ScrollConfiguration.of(context).copyWith(
                              dragDevices: {
                                ...ScrollConfiguration.of(context).dragDevices,
                                ui.PointerDeviceKind.mouse,
                              },
                            ),
                            child: SingleChildScrollView(
                              controller: _controller,
                              physics: _pinching && _pendingY != null
                                  ? const NeverScrollableScrollPhysics()
                                  : const ClampingScrollPhysics(),
                              child: SizedBox(
                                width: box.maxWidth,
                                height: _strip!.height,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          IgnorePointer(child: CustomPaint(painter: _Labels(info))),
        ],
      ),
    );
  }
}
