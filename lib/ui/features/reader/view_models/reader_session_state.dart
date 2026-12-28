import '../../../../domain/models/book.dart';
import '../../../../domain/models/book_document.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/models/picture_reading.dart';
import '../../../../domain/models/reading_settings.dart';
import '../../../../domain/services/book_progress.dart' as progress;
import '../../../../engine/layout/chapter_layout.dart';
import '../../../../engine/normalization/text_anchor.dart';
import '../../../../engine/parsers/epub/publication_spread_chapters.dart';

/// 阅读会话失败：书没了、正文缺失、没有章节。
class ReaderFailure implements Exception {
  const ReaderFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 阅读会话状态。
class ReaderSession {
  const ReaderSession({
    required this.book,
    required this.chapters,
    required this.chapterIndex,
    this.content,
    this.layout,
    this.pageIndex = 0,
    this.spreadTarget,
    this.pictures,
    this.viewportSignature,
    this.originalAnchor,
    this.originalFraction = 0,
    this.originalContentProgress = false,
    this.originalJump,
    this.scrolling = false,
    this.scrollAnchor,
    this.scrollJump,
    this.scrollSectionOffset,
    this.pdfAtEnd = false,
  });

  final Book book;

  /// 全书章节索引（按 ordinal）；正文按需读取
  final List<Chapter> chapters;
  final int chapterIndex;

  final bool scrolling;

  /// 原页滚动已抵达实际底部；只影响显示百分比，定位仍保存窗口顶部锚点。
  final bool pdfAtEnd;
  final Locator? scrollAnchor;
  final int? scrollSectionOffset;
  final ({int token, Locator locator, bool chapterOpening})? scrollJump;

  /// 完整章正文与排版。按节读取时，当前节正文随排版保存。
  final ChapterContent? content;
  final ChapterLayout? layout;
  final int pageIndex;

  /// 双列跳转和目录固定引起的重排都保留原文字位，翻到另一页后清除。
  final Locator? spreadTarget;

  final PictureReading? pictures;

  // 切回整图时保留锚点的原侧，但整图的显示、进度和书签仍按整张计算。
  ImageSide? get pictureSide => pictures?.sideAt(
    chapterIndex,
    saved: (scrolling ? scrollAnchor : spreadTarget)?.imageSide,
    scrolling: scrolling,
    spread: usesSimplifiedSpread,
  );

  (Object?, int, PictureReading?, ImageSide?) get visualPageKey =>
      (layout?.identity, pageIndex, pictures, pictureSide);

  /// 本次排版使用的参数签名；与新的参数不一致时需要重排
  final String? viewportSignature;

  /// 原书排版模式下由 WebView 上报换算出的位置。
  ///
  /// 非空表示「现在读的是原书排版」，位置以它为准（[currentAnchor]、进度、
  /// 书签都走它）；切回简化模式时清掉，位置重新由排版结果给出。
  final Locator? originalAnchor;

  /// 原书模式下的章内比例 0–1（上报值，用于切回简化模式前的换算与兜底）
  final double originalFraction;
  final bool originalContentProgress;

  /// 原书模式下的一次「章内定位」请求（进度滑块、书签回到原文、目录定位）。
  ///
  /// 原书模式没有简化排版可排，位置只能靠「切章 + 章内比例」表达；同一章内跳转
  /// 由正文区把这个请求下发给宿主页。[token] 递增，同一个位置连跳两次也能生效。
  final ({int token, double fraction, String? anchorId, String? title})?
  originalJump;

  bool get isReady => scrolling
      ? scrollAnchor != null
      : layout != null && layout!.pageCount > 0;

  /// 是否正在用原书排版（位置来自 WebView 上报）
  bool get isOriginal => originalAnchor != null;

  bool get usesSimplifiedSpread =>
      !scrolling &&
      !isOriginal &&
      layout?.options.settings.spreadEnabled == true;

  Chapter get chapter => chapters[chapterIndex];

  int get pageCount => layout?.pageCount ?? 0;

  /// 当前页的页首位置（重排后用它找回原句；书签与进度也用它）
  Locator? get currentAnchor {
    if (scrolling) return scrollAnchor;
    // 原书模式下排版结果可能是上一章的（甚至还没有），位置以上报值为准
    if (originalAnchor != null) return originalAnchor;
    final current = layout;
    if (current == null || !isReady) return null;
    final point =
        spreadTarget ?? current.beginLocatorOf(current.page(pageIndex));
    if (book.format.isImageArchive) {
      final side = pictureSide;
      if (point.imageResource != null &&
          (side == null || point.imageSide == side)) {
        return point;
      }
      return point.copyWith(
        imageResource:
            point.imageResource ?? content?.blocks.firstOrNull?.resourcePath,
        imageSide: side,
      );
    }
    return point;
  }

  // 竖排连续滚动复用双页排版。它的可见位置由右端文字列上报，
  // 不应把普通双页翻页时用于重定位的 spreadTarget 当成滚动进度。
  Locator? get _visibleColumn =>
      spreadTarget != null &&
          spreadTarget!.chapterId == chapter.id &&
          layout?.options.settings.pageTurnEffect == PageTurnEffect.scroll &&
          layout?.page(pageIndex)?.vertical != null
      ? spreadTarget
      : null;

  /// 当前页首的摘录（加书签时一起存，列表里展示）
  ///
  /// 原书模式没有排版结果，用上报位置换算出的 `Locator` 自带的摘录
  /// （它是从标准化正文里截出来的，与简化模式的摘录同源）。
  String get currentPageExcerpt {
    if (book.format.isImageArchive) {
      final fraction = scrolling ? scrollAnchor?.imageY : null;
      final side = switch (pictureSide) {
        ImageSide.left => ' · 左半',
        ImageSide.right => ' · 右半',
        null => '',
      };
      return '第 ${chapterIndex + 1} 页$side${fraction != null && fraction > 0 ? ' · ${(fraction * 100).toStringAsFixed(1)}%' : ''}';
    }
    if (scrolling) return scrollAnchor?.exact ?? '';
    final original = originalAnchor;
    if (original != null) return original.exact;
    final current = layout;
    if (current == null || !isReady) return '';
    final visible = _visibleColumn;
    if (visible != null && visible.exact.isNotEmpty) return visible.exact;
    final text = current.textOfPage(pageIndex).trim();
    return text.length <= 40 ? text : '${text.substring(0, 40)}…';
  }

  /// 章内进度 0–1（按内容位置，与排版无关）
  double get chapterProgress => scrolling
      ? _scrollFraction
      : isOriginal
      ? (originalContentProgress
            ? _anchorFraction(originalAnchor)
            : originalFraction)
      : (layout?.progressOfPage(pageIndex, visible: _visibleColumn) ?? 0);

  double _anchorFraction(Locator? anchor) => content == null || anchor == null
      ? 0
      : fractionOfLocator(
          content: content!,
          bookId: book.id,
          contentVersion: book.contentVersion,
          chapterId: chapter.id,
          locator: anchor,
        );

  double get _scrollFraction {
    if (book.format.isImageArchive) {
      final y = scrollAnchor?.imageY ?? 0;
      return pictures?.fraction(pictureSide, y) ?? y;
    }
    final current = content;
    if (current == null || scrollAnchor == null) return 0;
    final fraction = fractionOfLocator(
      content: current,
      bookId: book.id,
      contentVersion: book.contentVersion,
      chapterId: chapter.id,
      locator: scrollAnchor!,
    );
    final before = scrollSectionOffset;
    if (before == null) return fraction;
    return ((before + fraction * current.textLength) / chapter.textLength)
        .clamp(0.0, 1.0);
  }

  /// 全书进度 0–1：已完成章节的字数 + 本章已读位置（与排版无关）
  double get bookProgress {
    if (book.format.isImageArchive) return contentProgress;
    if (scrolling) return bookProgressAt(chapterIndex, _scrollFraction);
    if (isOriginal) {
      return bookProgressAt(chapterIndex, chapterProgress);
    }
    final current = layout;
    if (current == null) return 0;
    return bookProgressAt(chapterIndex, chapterProgress);
  }

  /// 按**内容文本长度**算的当前位置，与目录索引同一口径。
  ///
  /// 目录条目的进度是「章内字数 ÷ 本章字数」，字数里每块还带一个分隔符字符；
  /// 而原书模式上报的位置是版面比例（按页宽折算）。两者差 0.1% 到 0.4%
  /// （随块数增长），拿版面比例去比目录条目会差出一条：滑块下方的章名和
  /// 「下一章」会停在上一章、再点不动。这里用当前 `Locator` 反算文本比例，
  /// 与原书模式「按标题落点」后的上报位置正好对上（两边都是同一块的位置）。
  double get contentProgress {
    if (book.format.isImageArchive) {
      return bookProgressAt(chapterIndex, scrolling ? _scrollFraction : 0);
    }
    // 长 TXT 窗口已按真实段落累计字数，直接复用，避免首次绘制再扫整章。
    if (!scrolling && !isOriginal && layout?.paginatesInWindows == true) {
      return bookProgress;
    }
    if (scrolling && scrollSectionOffset != null) return bookProgress;
    final locator = currentAnchor;
    final chapterContent = content;
    if (locator == null ||
        chapterContent == null ||
        chapterContent.chapterId != chapter.id) {
      return bookProgress;
    }
    return bookProgressAt(
      chapterIndex,
      fractionOfLocator(
        content: chapterContent,
        bookId: book.id,
        contentVersion: book.contentVersion,
        chapterId: chapter.id,
        locator: locator,
      ),
    );
  }

  /// 章首图在目录章题之前。用章题查询当前目录项，实际进度和书签仍在图上。
  double? get scrollArtworkTocProgress {
    final body = content, anchor = scrollAnchor;
    if (!scrolling ||
        scrollJump?.chapterOpening != true ||
        anchor?.imageResource == null ||
        body == null) {
      return null;
    }
    final opening = publicationArtworkHeading(body, anchor!.blockId);
    if (opening == null || opening.image.id != anchor.blockId) return null;
    final fraction = _anchorFraction(
      anchor.copyWith(blockId: opening.heading.id, utf16Offset: 0),
    );
    final before = scrollSectionOffset;
    return bookProgressAt(
      chapterIndex,
      before == null
          ? fraction
          : (before + fraction * body.textLength) / chapter.textLength,
    );
  }

  double get tocContentProgress => scrollArtworkTocProgress ?? contentProgress;

  /// [bookProgressAt] 的逆运算：全书进度 → 某一章的章内比例（原书模式的落点用它）。
  static double? chapterFractionOf(
    double progress,
    List<Chapter> chapters,
    Book book,
    int index,
  ) {
    if (index < 0 || index >= chapters.length) return null;
    final total = book.textLength;
    final chapter = chapters[index];
    if (total <= 0 || chapter.textLength <= 0) return null;
    var before = 0;
    for (var i = 0; i < index; i++) {
      before += chapters[i].textLength;
    }
    // 旧版本把章内已读字数四舍五入成整数后再保存。恢复时补回半个字符，
    // 避免原本恰好位于页边界的比例因舍入略小，WebView floor 后退到前一页。
    return ((progress * total - before + 0.5) / chapter.textLength).clamp(
      0.0,
      1.0,
    );
  }

  /// 按「章内比例」算全书进度：已完成章的字数 + 本章字数 × 比例。
  double bookProgressAt(int index, double fraction) {
    if (book.format.isImageArchive) {
      return (index + fraction.clamp(0.0, 1.0)) / chapters.length;
    }
    return progress.bookProgressAt(chapters, book.textLength, index, fraction);
  }

  /// PDF原页按当前页数显示进度，最后一页显示100%；内容坐标继续供跳转使用。
  double readingProgressAt(int index, double fraction, {ImageSide? side}) {
    if (book.format.isImageArchive) {
      if (!scrolling) {
        final part = side ?? (index == chapterIndex ? pictureSide : null);
        return (index + (pictures?.fraction(part, 1) ?? 1)) / chapters.length;
      }
      return pdfAtEnd && index == chapterIndex
          ? 1
          : bookProgressAt(index, fraction);
    }
    if (book.format == BookFormat.pdf) {
      if (scrolling && pdfAtEnd && index == chapterIndex) return 1;
      if (!scrolling && (isOriginal || layout == null)) {
        return (index + 1) / chapters.length;
      }
      if (!scrolling &&
          index == chapterIndex &&
          index == chapters.length - 1 &&
          layout?.isComplete == true &&
          pageIndex == pageCount - 1) {
        return 1;
      }
    }
    return bookProgressAt(index, fraction);
  }

  double get readingProgress =>
      readingProgressAt(chapterIndex, chapterProgress);

  ReaderSession copyWith({
    Book? book,
    List<Chapter>? chapters,
    int? chapterIndex,
    ChapterContent? content,
    ChapterLayout? layout,
    int? pageIndex,
    Locator? spreadTarget,
    PictureReading? pictures,
    String? viewportSignature,
    Locator? originalAnchor,
    double? originalFraction,
    bool? originalContentProgress,
    ({int token, double fraction, String? anchorId, String? title})?
    originalJump,
    bool clearOriginalPosition = false,
    bool? scrolling,
    Locator? scrollAnchor,
    ({int token, Locator locator, bool chapterOpening})? scrollJump,
    int? scrollSectionOffset,
    bool? pdfAtEnd,
  }) => ReaderSession(
    book: book ?? this.book,
    chapters: chapters ?? this.chapters,
    pictures: pictures ?? this.pictures,
    chapterIndex: chapterIndex ?? this.chapterIndex,
    scrolling: scrolling ?? this.scrolling,
    scrollAnchor: scrollAnchor ?? this.scrollAnchor,
    scrollJump: scrollJump ?? this.scrollJump,
    scrollSectionOffset: !(scrolling ?? this.scrolling)
        ? null
        : content == null
        ? this.scrollSectionOffset
        : scrollSectionOffset,
    pdfAtEnd:
        pdfAtEnd ??
        (chapterIndex != null || scrollJump != null || originalJump != null
            ? false
            : this.pdfAtEnd),
    content:
        !(scrolling ?? this.scrolling) &&
            (layout?.readsBySection == true ||
                (this.scrollSectionOffset != null && content == null))
        ? null
        : content ?? this.content,
    layout: layout ?? this.layout,
    pageIndex: pageIndex ?? this.pageIndex,
    spreadTarget:
        spreadTarget ??
        (pageIndex == null && chapterIndex == null ? this.spreadTarget : null),
    viewportSignature: viewportSignature ?? this.viewportSignature,
    originalAnchor: clearOriginalPosition
        ? null
        : (originalAnchor ?? this.originalAnchor),
    originalFraction: clearOriginalPosition
        ? 0
        : (originalFraction ?? this.originalFraction),
    originalContentProgress:
        originalContentProgress ?? this.originalContentProgress,
    originalJump: originalJump ?? this.originalJump,
  );
}

/// 翻页结果：用于界面给出「已是第一页 / 最后一页」的反馈。
enum PageTurnResult { moved, atBookStart, atBookEnd, interrupted }
