import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../domain/models/book_document.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/services/txt_chapter_sections.dart';
import '../../../../domain/services/chapter_sections.dart';
import '../../../../engine/layout/layout_options.dart';
import '../../../../engine/layout/chapter_layout.dart';
import '../../../../engine/layout/scroll_chapter.dart';
import '../../../../engine/layout/block_measurement_cache.dart';
import '../../../../engine/layout/measured_paragraphs.dart';
import '../../../../engine/normalization/locator_mapper.dart';
import '../../../../engine/styles/css_layout_styles.dart';
import '../widgets/reader_performance.dart';

part 'scroll_window_position.dart';
part 'scroll_window_prefix.dart';

typedef ScrollEntry = ({
  int index,
  int section,
  int part,
  int partCount,
  bool chapterStart,
  bool chapterEnd,
  bool sectioned,
  int textOffset,
  ScrollChapter layout,
});
typedef _ScrollKey = (int, int, int);

extension on ScrollEntry {
  _ScrollKey get key => (index, section, part);
  bool before(_ScrollKey other) =>
      index < other.$1 ||
      (index == other.$1 &&
          (section < other.$2 || (section == other.$2 && part < other.$3)));
  bool get atStart => index == 0 && chapterStart;
  bool atEnd(int count) => index == count - 1 && chapterEnd;
}

/// 一次解码约八千字。滚动先排其中贴近目标的几段，滑近边界时再接着排。
class _ScrollSection {
  _ScrollSection(this.content, {required bool txt})
    : parts = !txt
          ? null
          : TxtChapterSections(
              content.blocks.map((block) => block.textLength),
              target: 800,
            );

  final ChapterContent content;
  final TxtChapterSections? parts;
  int get count => parts?.starts.length ?? 1;
  int offsetOf(int part) => parts?.starts[part].offset ?? 0;

  ChapterContent contentOf(int part) {
    final parts = this.parts;
    if (parts == null) return content;
    return ChapterContent(
      chapterId: content.chapterId,
      blocks: content.blocks.sublist(
        parts.starts[part].paragraph,
        part + 1 < parts.starts.length
            ? parts.starts[part + 1].paragraph
            : content.blocks.length,
      ),
      stylesJson: content.stylesJson,
    );
  }
}

enum _ScrollPlacement { idle, target, correction }

/// 保留可见章及前后章。章节增删时补偿滚动距离，屏幕上的文字位置不变。
class ScrollWindow extends ChangeNotifier {
  ScrollWindow({
    required this.bookId,
    required this.version,
    required this._chapters,
    required this.load,
    required this.onPosition,
    this.loadSections,
    this.prepareFonts,
    this.prepareResources,
    this.preparePaperHeight,
    this.prepareLastPage,
    this.onError,
    this.paragraphs,
  });
  final String bookId;
  final int version;
  List<Chapter> _chapters;
  List<Chapter> get chapters => _chapters;
  bool _changingContent = false;

  /// 只刷新字数时保留滚动手感。尾章变长、拆章或新增后续章节时，旧尾页的
  /// 留白和分段也可能改变。保留旧画面，等 open 按可见段落准备好再一次替换。
  bool updateChapters(List<Chapter> next) {
    final old = chapters;
    if (identical(old, next)) return false;
    _chapters = next;
    bool changed(int index) =>
        index >= next.length ||
        index >= old.length ||
        old[index].id != next[index].id ||
        !old[index].estimatedLength &&
            old[index].textLength != next[index].textLength ||
        index == old.length - 1 && old.length != next.length;
    _recent.removeWhere((key, _) => changed(key.$1));
    _sectionSources.removeWhere((index, _) => changed(index));
    _sections.removeWhere((key, _) => changed(key.$1));
    if (!_opening &&
        entries.isNotEmpty &&
        !entries.any((entry) => changed(entry.index)) &&
        !(busy && changed(entries.last.index + 1))) {
      return false;
    }
    _changingContent = true;
    _request++;
    _pageToken.cancel();
    return true;
  }

  final Future<ChapterContent> Function(Chapter) load;
  final Future<ChapterSections?> Function(Chapter)? loadSections;
  final PreparePublicationFonts? prepareFonts;
  final Future<double?> Function(String path, double width)? preparePaperHeight;
  final Future<ChapterLayout> Function(
    Chapter,
    ChapterContent,
    ChapterSections?,
    LayoutOptions,
    LayoutToken,
  )?
  prepareLastPage;
  LayoutToken _pageToken = LayoutToken(0);
  final void Function(ChapterContent, Locator, int?) onPosition;
  final Future<void> Function(ScrollChapter, double, double)? prepareResources;
  final void Function(Object, StackTrace)? onError;
  final controller = _AnchorScrollController();
  final _measurements = BlockMeasurementCache();
  final MeasuredParagraphs? paragraphs;
  List<ScrollEntry> entries = [];
  final _recent = <_ScrollKey, ScrollEntry>{};
  List<double> cellOffsets = const [0];
  // 正文、章首装饰和容器留白可能共用同一原文位置。列表按已排好的单元本身
  // 复用，增删前后章时仍能找回同一个单元；重新排版则交给新的单元绘制。
  Map<ScrollCell, int> _cellIndices = Map.identity();
  Key keyAt(int index) => ObjectKey(cellAt(index).cell);
  int? indexOfKey(Key key) => key is ObjectKey ? _cellIndices[key.value] : null;
  void _replace(List<ScrollEntry> next, {bool notify = false}) {
    final visibleKeys = {for (final entry in next) entry.key};
    for (final entry in entries) {
      // 两章共用现有块测量缓存的段数和字数预算；超长章离屏后正常释放。
      if (_changingContent ||
          !entry.layout.isComplete ||
          visibleKeys.contains(entry.key) ||
          entry.layout.content.displaySourceJson == null ||
          entry.layout.cells.length > _measurements.capacity ~/ 2 ||
          chapters[entry.index].textLength > _measurements.maxTextUnits ~/ 2) {
        continue;
      }
      // 精排短章来回滚动时复用已测好的格子与字体。只留两份离屏排版，不持有解码位图。
      _recent.remove(entry.key);
      _recent[entry.key] = entry;
      if (_recent.length > 2) _recent.remove(_recent.keys.first);
    }
    _recent.removeWhere((key, _) => visibleKeys.contains(key));
    entries = next;
    _changingContent = false;
    final offsets = <double>[0];
    final indices = Map<ScrollCell, int>.identity();
    // 换章时一次遍历同时生成高度和位置索引，避免为每一段再从窗口开头找所属章节。
    for (final entry in next) {
      for (final cell in entry.layout.cells) {
        indices[cell] = offsets.length - 1;
        offsets.add(offsets.last + cell.height);
      }
    }
    cellOffsets = offsets;
    _cellIndices = indices;
    if (notify) notifyListeners();
  }

  LayoutOptions? options;
  bool busy = false;
  bool _opening = false;
  _ScrollPlacement _placement = _ScrollPlacement.idle;
  _ScrollKey? _center;
  final _sectionSources = <int, Future<ChapterSections?>>{};
  final _sections = <(int, int), Future<_ScrollSection>>{};
  bool get reachesBookEnd =>
      entries.isNotEmpty && entries.last.atEnd(chapters.length);
  bool get isReady =>
      options != null && !_changingContent && !_opening && !isLanding;
  bool get isLanding => _placement != _ScrollPlacement.idle;

  /// 增删章节只校正坐标，和重新打开或跳转到另一个位置分开处理。
  bool get isCorrectingWindow =>
      !_opening && _placement == _ScrollPlacement.correction;

  bool _disposed = false;
  int _request = 0;
  int? _appliedJump;
  Locator? _landingAnchor;
  int get cellCount => cellOffsets.length - 1;
  double get height => entries.fold(0, (n, e) => n + e.layout.height);

  ({ScrollEntry entry, ScrollCell cell}) cellAt(int index) {
    for (final entry in entries) {
      if (index < entry.layout.cells.length) {
        return (entry: entry, cell: entry.layout.cells[index]);
      }
      index -= entry.layout.cells.length;
    }
    throw RangeError.index(index, entries);
  }

  Future<ChapterSections?> _sectionSource(int index) async {
    final loader = loadSections;
    final chapter = chapters[index];
    if (loader == null) {
      return null;
    }
    final source = _sectionSources.remove(index) ?? loader(chapter);
    _sectionSources[index] = source;
    while (_sectionSources.length > 4) {
      _sectionSources.remove(_sectionSources.keys.first);
    }
    try {
      return await source;
    } catch (_) {
      if (identical(_sectionSources[index], source)) {
        _sectionSources.remove(index);
      }
      rethrow;
    }
  }

  Future<_ScrollSection> _section(
    int index,
    int section,
    ChapterSections source,
  ) async {
    final key = (index, section);
    final payload =
        _sections.remove(key) ??
        measureReader('simplified.scroll.load', () async {
          return _ScrollSection(
            await source.readSection(section),
            txt: source is TxtChapterSource,
          );
        });
    _sections[key] = payload;
    while (_sections.length > 4) {
      _sections.remove(_sections.keys.first);
    }
    try {
      return await payload;
    } catch (_) {
      if (identical(_sections[key], payload)) _sections.remove(key);
      rethrow;
    }
  }

  Future<ScrollEntry> _prepare(
    _ScrollKey key,
    LayoutOptions value,
    int request, {
    bool extend = false,
  }) async {
    if (!_changingContent &&
        options?.layoutSignature == value.layoutSignature) {
      final held = entries.where((entry) => entry.key == key).firstOrNull;
      if (held != null && held.layout.isComplete) return held;
      final recent = _recent[key];
      if (recent != null &&
          recent.layout.options?.layoutSignature == value.layoutSignature) {
        return recent;
      }
    }
    final (index, section, part) = key;
    final source = await _sectionSource(index);
    if (_disposed || request != _request) {
      throw const ScrollPreparationCancelled();
    }
    final loaded = source == null
        ? null
        : await _section(index, section, source);
    if (_disposed || request != _request) {
      throw const ScrollPreparationCancelled();
    }
    final partCount = loaded?.count ?? 1;
    final content =
        loaded?.contentOf(part) ??
        await measureReader<ChapterContent>(
          'simplified.scroll.load',
          () => load(chapters[index]),
        );
    if (_disposed || request != _request) {
      throw const ScrollPreparationCancelled();
    }
    final chapterStart = section == 0 && part == 0;
    final chapterEnd =
        section + 1 == (source?.count ?? 1) && part + 1 == partCount;
    if (value.settings.useBookFontsInSimplified && prepareFonts != null) {
      // 字体匹配也需要作者样式，先走滚动的异步准备，后续直接命中同一份结果。
      await CssLayoutStyles.resolveForScroll(content, value);
      if (_disposed || request != _request) {
        throw const ScrollPreparationCancelled();
      }
    }
    final prepared =
        value.settings.useBookFontsInSimplified && prepareFonts != null
        ? await prepareFonts!(bookId, content, value)
        : value;
    ScrollEntry entry(ScrollChapter layout) => (
      index: index,
      section: section,
      part: part,
      partCount: partCount,
      chapterStart: chapterStart,
      chapterEnd: chapterEnd && layout.isComplete,
      sectioned: source != null,
      textOffset: source == null
          ? 0
          : source.offsetOf(section) + loaded!.offsetOf(part),
      layout: layout,
    );
    final layout = await measureReader(
      'simplified.scroll.layout',
      () => ScrollChapter.prepare(
        content,
        prepared,
        cancelled: () => _disposed || request != _request,
        chapterTitle: chapters[index].title,
        chapterStart: chapterStart,
        chapterEnd: chapterEnd,
        onPrefix: extend
            ? (prefix) => _appendPrefix(entry(prefix), value, request)
            : null,
        waitForFrame: extend ? () => _waitForFrame(request) : null,
        measurementCache: _measurements,
        paragraphs: paragraphs,
        preparePaperHeight: preparePaperHeight,
        bookEnd: chapterEnd && index == chapters.length - 1,
        prepareLastPage: prepareLastPage == null
            ? null
            : () async {
                try {
                  return await prepareLastPage!(
                    chapters[index],
                    content,
                    source,
                    value.singlePageForScrollTail,
                    _pageToken,
                  );
                } on LayoutCancelled {
                  if (_disposed || request != _request) {
                    throw const ScrollPreparationCancelled();
                  }
                  rethrow;
                }
              },
      ),
    );
    return entry(layout);
  }

  Future<ScrollEntry> _prepareNeighbor(
    ScrollEntry entry,
    LayoutOptions value,
    int request, {
    required bool forward,
  }) async {
    final index = entry.index, section = entry.section, part = entry.part;
    if (forward) {
      final next = entry.chapterEnd
          ? (index + 1, 0, 0)
          : part + 1 < entry.partCount
          ? (index, section, part + 1)
          : (index, section + 1, 0);
      // 只有已显示窗口的尾端允许原地延长，打开、跳转和向前补章都等完整结果。
      final extend =
          !_opening && entries.isNotEmpty && entries.last.key == entry.key;
      return _prepare(next, value, request, extend: extend);
    }
    if (part > 0) return _prepare((index, section, part - 1), value, request);
    final previousIndex = entry.chapterStart ? index - 1 : index;
    final source = await _sectionSource(previousIndex);
    final previousSection = entry.chapterStart
        ? (source?.count ?? 1) - 1
        : section - 1;
    final previous = source == null
        ? null
        : await _section(previousIndex, previousSection, source);
    return _prepare(
      (previousIndex, previousSection, (previous?.count ?? 1) - 1),
      value,
      request,
    );
  }

  Future<void> open(
    int index,
    LayoutOptions value,
    Locator? anchor, {
    int? jumpToken,
    bool animated = false,
    bool chapterOpening = false,
  }) async {
    final request = ++_request;
    _pageToken.cancel();
    _pageToken = LayoutToken(request);
    busy = true;
    _opening = true;
    try {
      final source = await _sectionSource(index);
      if (_disposed || request != _request) return;
      final section = anchor == null
          ? 0
          : source?.forBlock(anchor.blockId) ?? 0;
      final paragraph = anchor == null
          ? 0
          : source?.orderOf(anchor.blockId) ?? 0;
      final part = source is! TxtChapterSource || anchor == null
          ? 0
          : (await _section(index, section, source)).parts!.containingParagraph(
              paragraph - source.starts[section].paragraph,
            );
      if (_disposed || request != _request) return;
      final key = (index, section, part);
      final held =
          !_changingContent &&
              options?.layoutSignature == value.layoutSignature &&
              (entries.isEmpty || entries.last.layout.isComplete)
          ? entries.where((e) => e.key == key).firstOrNull
          : null;
      final heldBefore = entries
          .where((e) => e.before(key))
          .fold<double>(0, (sum, e) => sum + e.layout.height);
      double localOffset(ScrollEntry entry) {
        if (anchor == null) return 0;
        // 真正的文件开头也包括首块前的留白、装饰或隐藏锚点。
        // 后续读取小节的第一段仍按原文行定位。
        if (chapterOpening &&
            entry.chapterStart &&
            anchor.utf16Offset == 0 &&
            entry.layout.content.blocks.firstOrNull?.id == anchor.blockId) {
          return 0;
        }
        return entry.layout.viewportOffsetOf(
          anchor,
          chapterOpening: chapterOpening,
        );
      }

      final heldY = heldBefore + (held == null ? 0 : localOffset(held));
      final covered =
          entries.isNotEmpty &&
          (entries.first.atStart || heldY >= value.contentHeight) &&
          (reachesBookEnd || height - heldY >= value.contentHeight * 2);
      if (held != null && controller.hasClients && (covered || animated)) {
        final offset = heldY
            .clamp(
              controller.position.minScrollExtent,
              controller.position.maxScrollExtent,
            )
            .toDouble();
        await _prepareWindowResources(
          entries,
          offset,
          value.contentHeight,
          request,
        );
        if (_disposed || request != _request) return;
        _appliedJump = jumpToken;
        _landingAnchor = anchor;
        if (animated) {
          // 听书复用当前列表，逐帧平移；完成前不回报中途的页首位置。
          await controller.animateTo(
            offset,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeInOutCubic,
          );
          if (_disposed || request != _request) return;
          _opening = false;
          report();
          return;
        }
        _commitOffset(offset);
        return;
      }
      final target = await _prepare(key, value, request);
      final local = localOffset(target);
      final viewport = value.contentHeight;
      // 长章内已经有完整首屏和向回拖动的余量。落位后由 maintain 继续补章，
      // 避免为屏幕下方尚未露出的内容等完整下一章。
      final canShowNow =
          !target.sectioned &&
          _longChapter(target, viewport) &&
          local >= viewport * 2 &&
          target.layout.height - local >= viewport;
      final next = await _around(
        target,
        local,
        value,
        request,
        visibleOnly:
            canShowNow ||
            target.layout.content.pdfPage != null ||
            target.sectioned && (controller.hasClients || paragraph == 0),
      );
      if (_disposed || request != _request) return;
      final before = next
          .where((e) => e.before(key))
          .fold<double>(0, (sum, e) => sum + e.layout.height);
      // 新列表尚未布局，书尾可滚动的距离取新正文的长度。
      final total = next.fold<double>(
        0,
        (sum, entry) => sum + entry.layout.height,
      );
      final offset = (before + local)
          .clamp(0.0, math.max(0.0, total - value.contentHeight))
          .toDouble();
      await _prepareWindowResources(next, offset, value.contentHeight, request);
      if (_disposed || request != _request) return;
      options = value;
      _center = key;
      _appliedJump = jumpToken;
      _landingAnchor = anchor;
      _replace(next);
      _commitOffset(offset);
    } on ScrollPreparationCancelled {
      // 换字号、跳转或退出后，旧测量不再改动当前画面。
    } finally {
      if (!_disposed && request == _request) {
        busy = false;
        _opening = false;
        if (animated) _maintainLater();
      }
    }
  }

  void _commitOffset(double offset, {bool stop = true}) {
    final request = _request;
    _placement = stop ? _ScrollPlacement.target : _ScrollPlacement.correction;
    controller.landingOffset = offset;
    if (controller.hasClients) {
      final position = controller.position as _AnchorScrollPosition;
      if (stop) {
        position.landAt(offset);
      } else {
        position.alignAfterLayout = entries.any((entry) => entry.sectioned);
        position.pendingCorrection += offset - controller.offset;
      }
    }
    notifyListeners();
    // 更新可能发生在当前帧的布局之后。等新列表真正完成布局，才能用
    // 补偿后的距离回报位置，否则会拿旧距离去读新列表，并继续向前补错段。
    _awaitOffsetLayout(request);
  }

  void _awaitOffsetLayout(int request) {
    final binding = WidgetsBinding.instance;
    binding.scheduleFrameCallback((_) {
      binding.addPostFrameCallback((_) {
        if (_disposed || request != _request || !controller.hasClients) return;
        final position = controller.position as _AnchorScrollPosition;
        if (position.pendingCorrection != 0) {
          // RenderViewport 还没收到新列表，先保留已确认的位置。
          _awaitOffsetLayout(request);
          return;
        }
        _placement = _ScrollPlacement.idle;
        notifyListeners();
        report();
        _maintainLater();
      });
    });
  }

  ({ScrollEntry entry, double local, double before})? visible() {
    if (!controller.hasClients || entries.isEmpty) return null;
    var before = 0.0;
    final y = controller.offset;
    for (final entry in entries) {
      // 补偿做减法再加法后可能落在章界前几个小数位，不能误报为上一章。
      if (y + 0.00001 < before + entry.layout.height || entry == entries.last) {
        return (entry: entry, local: y - before, before: before);
      }
      before += entry.layout.height;
    }
    return null;
  }

  /// 关闭大图时按图片实际绘制范围判断，跨章、仅露出一部分的图片也算可见。
  bool showsImage(Locator locator) {
    if (!isReady || !controller.hasClients) return false;
    final width = options!.contentWidth;
    var top = controller.offset;
    final viewportHeight = controller.position.viewportDimension;
    for (final entry in entries) {
      final layout = entry.layout;
      final bottom = top + viewportHeight;
      if (bottom <= 0) break;
      if (layout.content.chapterId == locator.chapterId &&
          top < layout.height &&
          layout.cells.isNotEmpty) {
        final viewport = Rect.fromLTWH(0, top, width, viewportHeight);
        for (
          var i = layout.cellAt(top);
          i < layout.cells.length && layout.starts[i] < bottom;
          i++
        ) {
          final origin = Offset(0, layout.starts[i]);
          for (final image in layout.cells[i].positionedImages(width)) {
            if (image.block.blockId == locator.blockId &&
                viewport.overlaps(image.rect.shift(origin))) {
              return true;
            }
          }
        }
      }
      top -= layout.height;
    }
    return false;
  }

  void report() {
    if (_changingContent || _opening || isLanding) return;
    final current = visible();
    if (current == null || current.entry.layout.cells.isEmpty) return;
    final layout = current.entry.layout;
    final watch = readerPerformanceEnabled ? (Stopwatch()..start()) : null;
    final locator = layout.anchorAt(
      current.local,
      LocatorMapper(
        bookId: bookId,
        contentVersion: version,
        chapterId: chapters[current.entry.index].id,
      ),
      landing: _landingAnchor,
    );
    if (!identical(locator, _landingAnchor)) _landingAnchor = null;
    onPosition(
      layout.content,
      layout.withViewport(locator, current.local),
      _appliedJump,
    );
    if (watch != null) {
      readerPerf('simplified.scroll.report', watch.elapsedMicroseconds);
    }
  }

  _ScrollKey? _failedLookAhead;

  Future<void> maintain() async {
    if (_changingContent || busy || isLanding || options == null) return;
    final current = visible();
    if (current == null) return;
    final key = current.entry.key;
    final y = controller.offset, viewport = options!.contentHeight;
    // 一章可能只有封面或几十个字，必须按距离补齐，不能只看章数。
    bool? lookAhead;
    if (entries.last.layout.isComplete &&
        _center == key &&
        (entries.first.atStart || y >= viewport) &&
        (reachesBookEnd || height - y >= viewport * 2)) {
      // 长图文章节可能要几百毫秒才能排完。只在靠近窗口边界时，
      // 提前接一章或一节，不扩大短章、扫描页和图片集的常驻范围。
      if (_failedLookAhead == key || !_longChapter(current.entry, viewport)) {
        return;
      }
      final after = height - y - viewport;
      final up =
          !entries.first.atStart &&
          entries.first.key == key &&
          y < viewport * 5;
      final down =
          !reachesBookEnd && entries.last.key == key && after < viewport * 5;
      if (!up && !down) return;
      lookAhead = down && (!up || after < y);
    }
    busy = true;
    final request = _request;
    var retry = false;
    try {
      final List<ScrollEntry> next;
      if (!entries.last.layout.isComplete) {
        // 中途读取资源失败后保留已经显示的文字。重试补全同一段，不能越过它。
        final whole = await _prepare(entries.last.key, options!, request);
        next = [...entries.take(entries.length - 1), whole];
      } else if (lookAhead == null) {
        _failedLookAhead = null;
        next = await _around(current.entry, current.local, options!, request);
      } else {
        // 保留当前窗口另一端，防止向前补一章时移除刚读过的内容。
        // 提前读取失败仍可阅读本章，到原先的补章位置重试并按正常流程报告。
        try {
          final before = entries;
          final extra = await _prepareNeighbor(
            current.entry,
            options!,
            request,
            forward: lookAhead,
          );
          next = lookAhead ? [...before, extra] : [extra, ...before];
        } on ScrollPreparationCancelled {
          rethrow;
        } on Exception {
          if (!_disposed && request == _request) {
            _failedLookAhead = key;
            retry = true;
          }
          return;
        }
      }
      if (_disposed || request != _request) return;
      final visibleKey = visible()?.entry.key;
      if (visibleKey == null || !next.any((e) => e.key == visibleKey)) {
        retry = true;
        return;
      }
      _center = key;
      if (next.first.key == entries.first.key &&
          next.last.key == entries.last.key &&
          entries.last.layout.isComplete) {
        return;
      }
      // 使用完成时的距离，准备期间用户继续拖动也不会被拉回旧位置。
      var oldBefore = 0.0, newBefore = 0.0;
      for (final e in entries) {
        if (e.before(key)) oldBefore += e.layout.height;
      }
      for (final e in next) {
        if (e.before(key)) newBefore += e.layout.height;
      }
      final offset = controller.offset + newBefore - oldBefore;
      await _prepareWindowResources(
        next,
        offset,
        options!.contentHeight,
        request,
      );
      if (_disposed || request != _request) return;
      // 图片等待期间也可能继续拖动，最后补偿必须使用此刻的位置。
      final latest = visible()?.entry.key;
      if (latest == null || !next.any((e) => e.key == latest)) {
        retry = true;
        return;
      }
      final finalOffset = controller.offset + newBefore - oldBefore;
      _replace(next);
      _commitOffset(finalOffset, stop: false);
    } on ScrollPreparationCancelled {
      // 已有更新的定位请求。
    } finally {
      if (!_disposed && request == _request) {
        busy = false;
        // 快速反向后即使停在边缘、没有新的滚动事件，也要补此刻需要的方向。
        if (retry) scheduleMicrotask(_maintainLater);
      }
    }
  }

  void _maintainLater() => unawaited(
    maintain().catchError((Object error, StackTrace stack) {
      onError?.call(error, stack);
    }),
  );

  @override
  void dispose() {
    _disposed = true;
    _request++;
    _pageToken.cancel();
    _measurements.clear();
    _recent.clear();
    controller.dispose();
    super.dispose();
  }
}
