import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'dart:ui' as ui;

import '../../../../engine/layout/book_image_fit.dart';
import '../../../../engine/layout/book_background.dart'
    show blockBackgroundPaths;

import 'package:flutter_svg/flutter_svg.dart';

import '../../../../domain/repositories/chapter_content_repository.dart';
import '../../../../domain/models/book_document.dart';
import '../../../../core/diagnostics/app_errors.dart';
import 'page_canvas.dart';
import '../../../../core/io/remote_picture.dart';
import 'remote_picture_page.dart';
import 'remote_picture_view.dart';
import '../../../core/widgets/taletin_loading_art.dart';
import '../../../../engine/layout/chapter_paginator.dart'
    show PageFragment, backgroundFrames;
import '../../../../engine/layout/math_typesetting.dart';
import 'book_paper.dart';
import 'turn_trace.dart';
import 'book_box_paint.dart';
import 'block_background_paint.dart';
import 'book_colors.dart';
import 'background_image_color.dart';
import 'book_svg_picture.dart';
import 'book_raster_size.dart';
import 'picture_raster.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/theme/paper_bar_colors.dart';
part 'prepared_paper_surface.dart';
part 'prepared_picture.dart';
part 'prepared_svg.dart';

/// 一页内容的绘制材料。准备正文及书内背景图片，不对整页抓图。
/// 调用方须等 load 完成再展示，并在替换或丢弃过期结果时 dispose。
class PreparedPage {
  PreparedPage._(
    this.page,
    this._images, {
    this.previewKey,
    Map<String, File>? pictureFiles,
    ui.Image? background,
    Color? backdrop,
  }) : _pictureFiles = pictureFiles ?? {},
       backgroundImage = background ?? page.theme.texture?.image.clone(),
       backdrop =
           backdrop ??
           adaptSurface(
             page.cssBackground?.background ?? page.theme.background,
             page.theme.background,
           );
  final Color backdrop;
  static final _paperColors = Expando<({Object key, Future<Color> color})>();

  /// 预备和正式绘制使用同一底色，否则有书内根背景时会生成两份文字缓存。
  void prepareText() =>
      page.prepareText(backdrop: page.cssBackground == null ? null : backdrop);

  // 页图、邻页缓存各自持有图片句柄，切换背景释放设置层引用时不影响在途绘制。
  final ui.Image? backgroundImage;
  ui.Picture? _edgePicture;
  Object? _edgeKey;

  final Map<String, File> _pictureFiles;
  final (String, String)? previewKey;
  bool get originalAvailable =>
      previewKey != null &&
      page.resolveResource(previewKey!.$1) != previewKey!.$2;
  final PageCanvas page;
  final Map<String, ImageInfo?> _images;
  ui.Image? get archiveFrame => _images.values.singleOrNull?.image;
  bool get hasBookImages => _images.values.any((image) => image != null);
  bool get hasFailedImages => _images.values.any((image) => image == null);

  ui.Image? pictureFrame(String key, File file) =>
      identical(_pictureFiles[key], file) ? _images[key]?.image : null;

  /// 相邻页常使用同一张纸纹。独立句柄指向同一份解码像素时只占一份预算。
  int countImageBytes(Map<String, List<ui.Image>> seen) {
    var bytes = 0;
    for (final entry in _images.entries) {
      final image = entry.value?.image;
      if (image == null) continue;
      final versions = seen.putIfAbsent(entry.key, () => []);
      if (versions.any(image.isCloneOf)) continue;
      versions.add(image);
      bytes += image.width * image.height * 4;
    }
    return bytes;
  }

  /// ImageInfo.clone产生独立句柄；比较底层像素身份，避免误用重新加载的图片。
  bool sameImagesAs(PreparedPage other) =>
      _images.length == other._images.length &&
      _images.entries.every((entry) {
        if (!other._images.containsKey(entry.key)) return false;
        final next = other._images[entry.key];
        return entry.value == null
            ? next == null
            : next != null && entry.value!.image.isCloneOf(next.image);
      });

  /// 动画交给静态页时共享已解码图片，各自持有可独立释放的引用。
  PreparedPage clone() => PreparedPage._(
    page,
    _cloneLocalImages(),
    pictureFiles: Map.of(_pictureFiles),
    previewKey: previewKey,
    background: backgroundImage?.clone(),
    backdrop: backdrop,
  );

  /// 复用图片像素，重新绑定本次翻页的外观；不能把预取时的信息行一起冻住。
  PreparedPage cloneFor(PageCanvas appearance) => PreparedPage._(
    appearance,
    _cloneLocalImages(),
    pictureFiles: Map.of(_pictureFiles),
    previewKey: previewKey,
    backdrop: appearance.cssBackground?.backgroundImage == null
        ? null
        : backdrop,
  );

  // 下载状态会在两次翻页之间变化。每次动画从正在显示的图片重新取帧。
  Map<String, ImageInfo?> _cloneLocalImages() => {
    for (final entry in _images.entries)
      if (!RemotePicture.isResource(entry.key) ||
          identical(_pictureFiles[entry.key], page.cachedPicture(entry.key)) &&
              _pictureFiles.containsKey(entry.key))
        entry.key: entry.value?.clone(),
  };

  static bool _available(PageCanvas page, String path) {
    if (!RemotePicture.isResource(path)) return true;
    final book = page.pictures?.call();
    return book != null && (!book.opened || book.cachedFile(path) != null);
  }

  // 邻页可能在下载结束前就已准备。命中旧材料时核对这一页的文件身份。
  bool picturesCurrent(PageCanvas appearance) => pictureSlots(appearance).every(
    (slot) =>
        identical(appearance.cachedPicture(slot.key), _pictureFiles[slot.key]),
  );

  static bool needsImages(PageCanvas page) =>
      page.backgroundPaths.isNotEmpty ||
      page.layout
              .page(page.pageIndex)
              ?.paintFragments
              .any(
                (f) =>
                    (f.imageSize != null &&
                        f.block.resourcePath != null &&
                        _available(page, f.block.resourcePath!)) ||
                    f.block
                        .inlineImagesInLines(f.lineFrom, f.lineTo)
                        .any((i) => _available(page, i.resourcePath)),
              ) ==
          true;

  /// 纯文字页同步就绪，翻页时不插入一帧加载画面。
  static PreparedPage? textOnly(PageCanvas page) {
    if (needsImages(page)) return null;
    final slots = pictureSlots(page);
    if (slots.isNotEmpty) {
      page.pictures?.call().prioritizeNearby(slots.map((s) => s.key));
    }
    final ready = PreparedPage._(page, {});
    if (ready.hasBarColors(page)) return ready;
    ready.dispose();
    return null;
  }

  static Future<PreparedPage> load(
    PageCanvas page,
    ImageConfiguration configuration, {
    PreparedFormulaImages? formulas,
  }) async {
    final background = page.theme.texture?.image.clone();
    final slice = page.layout.page(page.pageIndex);
    final root = page.cssBackground?.backgroundImage;
    final blockBackgrounds = <String>{
      // 竖排题签可以只有绘制框，没有横排的 PageFragment。
      for (final frame in slice?.vertical?.frames ?? const [])
        if (frame.box.backgroundImage case final image?) image.path,
      for (final f in slice?.paintFragments ?? const <PageFragment>[])
        ...blockBackgroundPaths(f.block),
    };
    final backgrounds = {?root?.path, ...blockBackgrounds};
    final ratio = configuration.devicePixelRatio ?? 1;
    final paths = <String>{
      ...backgrounds,
      for (final fragment
          in page.layout.page(page.pageIndex)?.paintFragments ?? []) ...{
        if (fragment.block.kind == BlockKind.image &&
            fragment.block.resourcePath != null &&
            fragment.imageSize != null)
          fragment.block.resourcePath!,
        for (final image in fragment.block.inlineImagesInLines(
          fragment.lineFrom,
          fragment.lineTo,
        ))
          image.resourcePath,
      },
    };
    if (paths.any(RemotePicture.isResource)) {
      await page.pictures?.call().prepareNearby(paths);
    }
    final pictureFiles = <String, File>{
      for (final path in paths.where(RemotePicture.isResource))
        path: ?page.cachedPicture(path),
    };
    paths.removeWhere(
      (path) =>
          RemotePicture.isResource(path) && !pictureFiles.containsKey(path),
    );
    final formulaSizes = <String, Size>{};
    final rasterSizes = BookRasterSizes();
    for (final fragment in slice?.paintedImages ?? const <PageFragment>[]) {
      final block = fragment.block;
      if (block.resourcePath case final path?) {
        rasterSizes.include(path, fragment.imageSize!, block.imageFit);
        if (path.startsWith(MathTypesetting.resourcePrefix)) {
          final natural = fragment.imageSize!;
          if (natural.width > (formulaSizes[path]?.width ?? 0)) {
            formulaSizes[path] = natural;
          }
        }
      }
    }
    for (final fragment
        in page.layout.page(page.pageIndex)?.paintFragments ?? const []) {
      for (final visual in fragment.positionedInlineImages) {
        rasterSizes.include(
          visual.image.resourcePath,
          visual.rect.size,
          visual.image.imageFit,
        );
        if (visual.image.formula == null) continue;
        final previous = formulaSizes[visual.image.resourcePath];
        if (previous == null || previous.width < visual.rect.width) {
          formulaSizes[visual.image.resourcePath] = visual.rect.size;
        }
      }
    }
    // 只记录页坐标、资源个数和耗时，不输出正文或图片路径。
    final label =
        'simplified images chapter=${page.layout.chapterId} '
        'page=${page.pageIndex} count=${paths.length}';
    try {
      final images = await traceTurnStep(
        label,
        () => Future.wait(
          paths.indexed.map((entry) {
            final (index, path) = entry;
            final raster = rasterSizes.decodeSize(
              path,
              ratio: ratio,
              paper: page.paperSize ?? page.layout.contentSize,
              root: root,
              blockBackground: blockBackgrounds.contains(path),
            );
            return traceTurnStep(
              '$label image=$index '
              'svg=${path.toLowerCase().endsWith('.svg')}',
              () => pictureFiles.containsKey(path)
                  ? _loadImage(
                      cachedPictureProvider(pictureFiles[path]!, raster.pixels),
                      configuration,
                    )
                  : _loadPageImage(
                      File(page.resolveResource(path)),
                      configuration,
                      formulas: formulas,
                      pdfScan: page.pdfScan?.call(path),
                      formulaColor:
                          path.startsWith(MathTypesetting.resourcePrefix)
                          ? page.theme.primary
                          : null,
                      targetSize: formulaSizes[path],
                      rasterSize: raster.pixels,
                      cover: raster.cover,
                      backgroundSize: backgrounds.contains(path)
                          ? page.layout.contentSize
                          : null,
                    ),
            );
          }),
        ),
      );
      final ready = PreparedPage._(
        page,
        Map.fromIterables(paths, images),
        pictureFiles: pictureFiles,
        background: background,
        backdrop: await _backgroundColor(
          page,
          Map.fromIterables(paths, images),
        ),
      );
      final cache = page.barCache;
      if (cache != null && !ready.hasBarColors(page)) {
        try {
          await ready.surfaceFor(page).prepareColors(cache);
        } catch (_) {
          for (final info in ready._images.values) {
            info?.dispose();
          }
          rethrow;
        }
      }
      return ready;
    } catch (_) {
      background?.dispose();
      rethrow;
    }
  }

  /// 少量缩图采样只在准备阶段做，背景很深时页眉页脚与正文不能仍用纸面黑字。
  static Future<Color> _backgroundColor(
    PageCanvas page,
    Map<String, ImageInfo?> images,
  ) async {
    final box = page.cssBackground;
    final fallback = box?.background ?? page.theme.background;
    final image = images[box?.backgroundImage?.path]?.image;
    if (image == null) return adaptSurface(fallback, page.theme.background);
    // 章内各页用同一纸纹、同一尺寸和纸色。并行准备邻页时只做一次 GPU 采样。
    final content = page.layout.content;
    final key = (
      page.layout.options.layoutSignature,
      page.theme.background,
      box!.background,
      page.resolveResource(box.backgroundImage!.path),
    );
    final cached = _paperColors[content];
    if (cached?.key == key) return cached!.color;
    final color = averageBackgroundColor(page.layout.contentSize, (canvas) {
      final rect = Offset.zero & page.layout.contentSize;
      canvas.drawRect(rect, Paint()..color = page.theme.background);
      paintBookBoxRect(
        canvas,
        rect,
        box,
        page.theme,
        images: (path) => images[path],
      );
    });
    _paperColors[content] = (key: key, color: color);
    try {
      return await color;
    } catch (_) {
      if (identical(_paperColors[content]?.color, color)) {
        _paperColors[content] = null;
      }
      rethrow;
    }
  }

  /// SVG 也先生成固定图像，避免扫描中出现占位后补图。
  static Future<ImageInfo?> _loadPageImage(
    File file,
    ImageConfiguration configuration, {
    Color? formulaColor,
    PreparedFormulaImages? formulas,
    Size? targetSize,
    PdfScanLoader? pdfScan,
    Size? backgroundSize,
    Size? rasterSize,
    bool cover = false,
  }) async {
    if (!file.path.toLowerCase().endsWith('.svg')) {
      return _loadImage(
        bookRasterProvider(file, rasterSize, cover: cover, pdfScan: pdfScan),
        configuration,
      );
    }
    final ratio = configuration.devicePixelRatio ?? 1;
    if (formulaColor != null && targetSize != null && backgroundSize == null) {
      return _PendingFormula.load(
        file,
        targetSize,
        ratio,
        formulaColor,
        formulas,
      );
    }
    return _renderPageSvg(
      file,
      ratio,
      formulaColor,
      targetSize,
      backgroundSize,
    );
  }

  /// 复用 Flutter 图片缓存；持有监听器给出的 ImageInfo，释放时不清全局缓存。
  /// 动图固定为取得的首帧，保证同一次折页的正反面内容一致。
  static Future<ImageInfo?> _loadImage(
    ImageProvider provider,
    ImageConfiguration configuration,
  ) async {
    final result = Completer<ImageInfo?>();
    final stream = provider.resolve(configuration);
    final listener = ImageStreamListener(
      (info, _) {
        if (result.isCompleted) {
          info.dispose();
        } else {
          result.complete(info);
        }
      },
      onError: (Object error, StackTrace? stack) {
        AppErrors.report(
          error,
          stack ?? StackTrace.current,
          operation: '正文图片加载失败',
          notify: false,
        );
        traceTurn('image-error $error');
        if (!result.isCompleted) result.complete(null);
      },
    );
    stream.addListener(listener);
    try {
      final image = await result.future;
      // 缺失文件的失败流也可能留在Flutter缓存里；文件补齐后必须能重新解码。
      // 仅移除这一张失败图片，不清空其它已准备好的页面。
      if (image == null) await provider.evict(configuration: configuration);
      return image;
    } finally {
      stream.removeListener(listener);
    }
  }

  /// 章末补纸仅重画纸面的书内配色和纹理。正文图片与文字仍只画在原页。
  void paintChapterPaper(Canvas canvas, Rect bounds, [PageCanvas? appearance]) {
    final page = appearance ?? this.page;
    final box = page.cssBackground;
    if (box == null) return;
    paintBookBoxRect(
      canvas,
      bounds,
      box,
      page.theme,
      images: (path) => _images[path],
      paintShadows: page.paintShadows,
    );
  }

  Color paperInformationColor(Color secondary) => adaptInk(
    secondary,
    backdrop,
    backdrop.computeLuminance() < .4 ? const Color(0xffeeeeee) : secondary,
  );

  /// size 是包含页边距的整页尺寸；正文仍按排版时的尺寸居中，不能重新断行。
  void paint(
    Canvas canvas,
    Size size, {
    PageCanvas? appearance,
    bool paintBackground = true,
    bool paintPaper = true,
    bool paintRemote = true,
    Offset? clippedBodyOrigin,
  }) {
    final page = appearance ?? this.page;
    final content = page.layout.contentSize;
    final background = identical(page.theme.texture, this.page.theme.texture)
        ? backgroundImage
        : page.theme.texture?.image;
    final side = page.information?.spreadSide;
    final edges = page.information?.bookEdges ?? false;
    final paper = side == null
        ? readingPaperBounds(size, edges: edges)
        : spreadLeafBounds(size, side, edges: edges);
    // 双页共用同一份排版，图随实际纸面居中，正文仍留在原来的列内。
    final artworkShift = side == null
        ? 0.0
        : spreadArtworkShift(
            size,
            side,
            edges: edges,
            margins: page.layout.options.settings.pageMargins,
          );
    canvas.save();
    canvas.clipRect(paper, doAntiAlias: false);
    if (paintBackground) {
      paintReadingBackground(
        canvas,
        paper.size,
        page.theme.background,
        background,
        origin: paper.topLeft,
      );
    }
    if (paintPaper) paintChapterPaper(canvas, paper, page);
    // 竖排滚动已经单独画了固定的信息栏，裁剪到正文的片段只需要正文原点。
    final information = clippedBodyOrigin != null
        ? null
        : page.cssBackground == null
        ? page.information
        : page.information?.withColor(
            paperInformationColor(page.theme.secondary),
          );
    canvas.save();
    final infoTop = information?.top ?? 0;
    final origin =
        clippedBodyOrigin ??
        page.layout.options.pageOrigin(
          size,
          top: infoTop,
          bottom: information?.bottom ?? 0,
          side: side,
        );
    canvas.translate(origin.dx, origin.dy);
    page.paintText(
      canvas,
      paintImageBoxes: false,
      images: (path) => _images[path],
      backdrop: page.cssBackground == null ? null : backdrop,
    );
    for (final fragment
        in page.layout.page(page.pageIndex)?.paintedImages ??
            const <PageFragment>[]) {
      final path = fragment.block.resourcePath;
      if (path == null) continue;
      final block = fragment.block;
      final rect = fragment.imageRectIn(
        content.width,
        artworkShift: artworkShift,
      )!;
      if (block.box case final box?) {
        paintImageBox(
          canvas,
          rect,
          box,
          page.theme,
          images: (path) => _images[path],
          paintShadows: page.paintShadows,
        );
      }
      _paintPageImage(
        canvas,
        rect,
        path,
        block.alt,
        block.imageFit,
        paintRemote,
      );
    }
    // 行内图片：位置来自测量结果（行号、行内横坐标、行内纵坐标），
    // 文字层已经按分段画好，这里只补图片。
    for (final fragment
        in page.layout.page(page.pageIndex)?.paintFragments ?? []) {
      if (fragment.frameOnly) continue;
      final block = fragment.block;
      final images = block
          .inlineImagesInLines(fragment.lineFrom, fragment.lineTo)
          .toList();
      if (images.isEmpty) continue;
      final maxWidth = block.layoutWidth ?? page.layout.contentSize.width;
      var top = fragment.y + block.textTopOf(fragment.lineFrom);
      var lineIndex = fragment.lineFrom;
      for (final image in images) {
        while (lineIndex < image.line) {
          top += block.lines[lineIndex].height;
          lineIndex++;
        }
        final left =
            block.inset +
            block.horizontalOffset(image.line, maxWidth) +
            image.left;
        final rect = Offset(left, top + image.top) & image.size;
        _paintPageImage(
          canvas,
          rect,
          image.resourcePath,
          image.alt,
          image.imageFit,
          paintRemote,
        );
      }
    }
    canvas.restore();
    if (information != null) {
      Color? chapterInk;
      if (information.visible && information.spreadSide != 1) {
        final at = Offset(information.inset + 2, (16 + infoTop) / 2) - origin;
        // 负外边距可把正文底色画到页眉。只检查碰到章名的片段，页脚仍用纸面颜色。
        Color? surface;
        for (final f
            in page.layout.page(page.pageIndex)?.paintFragments ??
                const <PageFragment>[]) {
          if (at.dy < f.y || at.dy >= f.y + f.height) continue;
          for (final frame in backgroundFrames(
            f.block,
            includePlainBox: true,
          )) {
            final color = frame.box.background;
            if (color == null ||
                !(containerBackgroundPart(f, frame)?.$1.contains(at) ??
                    false)) {
              continue;
            }
            surface = Color.alphaBlend(
              adaptSurface(color, page.theme.background),
              surface ?? backdrop,
            );
          }
        }
        if (surface != null) {
          chapterInk = adaptInk(
            information.color,
            surface,
            surface.computeLuminance() < .18 ? Colors.white : Colors.black,
          );
        }
      }
      information.paint(
        canvas,
        size,
        paintMenu: false,
        chapterColor: chapterInk,
      );
    }
    canvas.restore();
    if (paintBackground && edges && side == null) {
      final surface = PaperSurface(
        size,
        page.theme,
        background,
        true,
        left: this,
      );
      paintEdges(canvas, surface);
    }
    page.information?.searchMenu?.paint(canvas, size);
  }

  /// 放大时继续用已经准备好的图片和矢量文字，避免重新解码或生成超大整表位图。
  void paintVerticalTable(Canvas canvas, Rect preview) {
    final slice = page.layout.page(page.pageIndex)!;
    canvas.save();
    canvas.clipRect(preview);
    page.paintText(canvas, images: (key) => _images[key], backdrop: backdrop);
    for (final f in slice.paintedImages) {
      final path = f.block.resourcePath;
      final rect = f.imagePlacement;
      if (rect == null || path == null || !rect.overlaps(preview)) continue;
      _paintPageImage(canvas, rect, path, f.block.alt, f.block.imageFit, true);
    }
    canvas.restore();
  }

  /// 画一张正文图片；解码失败时保留原尺寸，并用替代文字占位。
  void _paintPageImage(
    Canvas canvas,
    Rect rect,
    String path,
    String? alt,
    BookImageFit? fit,
    bool paintRemote,
  ) {
    if (RemotePicture.isResource(path)) {
      if (!paintRemote) return;
      final file = page.cachedPicture(path);
      final frame = file == null
          ? null
          : (identical(_pictureFiles[path], file)
                    ? _images[path]?.image
                    : null) ??
                (_frozenPictures ? null : visiblePictureFrame(file));
      if (frame != null) {
        paintImage(
          canvas: canvas,
          rect: rect,
          image: frame,
          fit: BoxFit.contain,
        );
      } else {
        final size = math.min(52.0, rect.shortestSide);
        canvas.save();
        canvas.translate(rect.center.dx - size / 2, rect.center.dy - size / 2);
        TaleTinLoadingPainter(
          const AlwaysStoppedAnimation(.5),
          page.theme.secondary,
        ).paint(canvas, Size.square(size));
        canvas.restore();
      }
      return;
    }
    final image = _images[path];
    if (image != null) {
      if (fit?.quarterTurn == true) {
        canvas.save();
        canvas.translate(rect.right, rect.top);
        canvas.rotate(math.pi / 2);
        paintImage(
          canvas: canvas,
          rect: Offset.zero & rect.size.flipped,
          image: image.image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.medium,
        );
        canvas.restore();
        return;
      }
      if (fit != null) {
        canvas.save();
        canvas.clipRect(rect);
      }
      paintImage(
        canvas: canvas,
        rect: fit?.destination(rect) ?? rect,
        image: image.image,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
      );
      if (fit != null) canvas.restore();
      return;
    }
    // 与静态页一样，失败时保留原图尺寸和替代文字，不改变后续正文位置。
    canvas.drawRect(
      rect,
      Paint()..color = page.theme.secondary.withValues(alpha: 0.08),
    );
    final label = TextPainter(
      text: TextSpan(
        text: alt?.isNotEmpty == true ? alt : '图片无法显示',
        style: TextStyle(
          fontSize: 12,
          color: page.theme.secondary,
          fontFamily: page.information?.fontFamily,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      textScaler: page.layout.options.textScaler,
    )..layout(maxWidth: rect.width);
    canvas.save();
    canvas.clipRect(rect);
    label.paint(
      canvas,
      rect.center - Offset(label.width / 2, label.height / 2),
    );
    canvas.restore();
    label.dispose();
  }

  bool _frozenPictures = false;
  void freezeRemotePictures() {
    if (_frozenPictures) return;
    _frozenPictures = true;
    for (final slot in pictureSlots(page)) {
      final file = page.cachedPicture(slot.key);
      if (file == null) continue;
      final frame = visiblePictureFrame(file);
      if (frame != null &&
          !(_images[slot.key]?.image.isCloneOf(frame) ?? false)) {
        _images[slot.key]?.dispose();
        _pictureFiles[slot.key] = file;
        _images[slot.key] = ImageInfo(image: frame.clone());
      }
    }
  }

  void dispose() {
    _edgePicture?.dispose();
    backgroundImage?.dispose();
    for (final image in _images.values) {
      image?.dispose();
    }
    _images.clear();
  }
}
