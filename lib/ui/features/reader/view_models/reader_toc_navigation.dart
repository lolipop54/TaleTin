part of 'reader_session_view_model.dart';

/// 这本书的真实目录（导入时写进 `content/<版本>/manifest.json`）。
///
/// 不分卷的书是「一层叶子」，带卷的书是「卷 → 章」两层；读不出来时返回空表，
/// 界面降级为按章节平铺（设计文档 6.2）。
final bookTocProvider = FutureProvider.family<List<TocNode>, String>((
  ref,
  bookId,
) async {
  final book = await ref.watch(bookRepositoryProvider).findById(bookId);
  if (book == null) return const [];
  return ref
      .read(chapterContentRepositoryProvider)
      .toc(bookId, book.contentVersion);
});

/// 简化排版的目录面板、章名和上下章跳转共用补齐后的条目。
final readerDisplayTocProvider = FutureProvider.autoDispose
    .family<List<TocNode>, String>((ref, bookId) async {
      final (format, chapters) = ref.watch(
        readerSessionProvider(bookId)
            .select((s) => (s.value?.book.format, s.value?.chapters)),
      );
      final original = ref.watch(
        readerSettingsProvider(bookId)
            .select((s) => s.value?.layoutMode.isOriginal),
      );
      final nodes = await ref.watch(bookTocProvider(bookId).future);
      if (format?.usesOriginalWebView != true ||
          original != false ||
          chapters == null ||
          nodes.length >= chapters.length) {
        return nodes;
      }
      return backgroundCompute(_completeReaderToc, (
        nodes,
        chapters,
      ), enabled: largeToc(nodes, chapters.length, backgroundListThreshold));
    });

List<TocNode> _completeReaderToc((List<TocNode>, List<Chapter>) input) =>
    completeFlatToc(input.$1, input.$2);

mixin _ReaderTocNavigation
    on
        AsyncNotifier<ReaderSession>,
        _ReaderOriginalPosition,
        _ReaderScrollPosition {
  Future<void> beginManualReading();
  Future<void> goToChapter(int index);
  Future<void> waitForTocPosition();

  int _tocPresentationToken = 0;
  ({int token, int chapter, Completer<void> done})? _tocPresentation;

  int? get originalTocPresentationToken => _tocPresentation?.token;

  /// 目录目标已定位、原生画面已绘制、真实位置已回报，才能撤去跳转遮盖。
  /// 页首可能是标题前的图片或正文，不能要求它等于目录标题。
  void completeOriginalTocPresentation(int? token, int chapter) {
    final pending = _tocPresentation;
    if (pending != null &&
        pending.token == token &&
        pending.chapter == chapter &&
        !pending.done.isCompleted) {
      pending.done.complete();
    }
  }

  /// 从目录跳转：记下最近一次跳转前的位置，供正文中的返回面板使用。
  ///
  /// [rememberReturn] 为 false 时不记「刚才位置」——「上一章/下一章」按钮也走
  /// 这里（同一文件内的章要靠锚点定位），但按钮不是目录跳转，不该留下返回点。
  Future<void> goToChapterFromToc(
    String chapterId, {
    String? title,
    String? anchorId,
    bool rememberReturn = true,
    bool exactLink = false,
  }) {
    Future<void> jump() => _goToChapterFromToc(
      chapterId,
      title: title,
      anchorId: anchorId,
      exactLink: exactLink,
    );
    if (!rememberReturn) return jump();
    return ref.read(readerProgressReturnProvider(bookId).notifier).jump(
      () async {
        await jump();
        await waitForTocPosition();
      },
    );
  }

  Future<void> _goToChapterFromToc(
    String chapterId, {
    String? title,
    String? anchorId,
    required bool exactLink,
  }) async {
    final sectionBlock = TxtChapterSections.blockOfAnchor(anchorId);
    final before = state.value;
    if (before != null && before.book.format.isImageArchive) {
      // 卷名和缩略图已有精确目标，直接定位，避免为查同名文字再解压一遍。
      await goToLocator(
        Locator(
          bookId: bookId,
          contentVersion: before.book.contentVersion,
          chapterId: chapterId,
          blockId: 'b0',
          utf16Offset: 0,
        ),
      );
      return;
    }
    if (before?.book.format == BookFormat.txt && sectionBlock != null) {
      // 分节定位沿用原章号和真实段落号，直接走通用的跳转及保存流程。
      await goToLocator(
        Locator(
          bookId: bookId,
          contentVersion: before!.book.contentVersion,
          chapterId: chapterId,
          blockId: sectionBlock,
          utf16Offset: 0,
        ),
      );
      return;
    }
    cancelProgressNavigation();
    await beginManualReading();
    _clearRestoredPosition();
    final session = state.value;
    if (session == null || (!_mode.isOriginal && !session.isReady)) return;
    final index = session.chapters.indexWhere((c) => c.id == chapterId);
    if (index < 0) return;
    final scrollChapterEntry =
        !exactLink &&
        session.scrolling &&
        !_mode.isOriginal &&
        session.book.format.usesOriginalWebView;
    if (scrollChapterEntry && (anchorId == null || anchorId.isEmpty)) {
      // 文件目录指向整章：第一项可能是插图、序文或装饰，不能先搜索同名标题。
      await requestScrollChapter(index, chapterOpening: true);
      return;
    }
    Future<void> land(Locator target) async {
      if (scrollChapterEntry) {
        requestScrollPosition(target, chapterOpening: true);
      } else {
        await goToLocator(target);
      }
    }

    if (session.book.format == BookFormat.pdf) {
      final content = await ref
          .read(chapterContentRepositoryProvider)
          .chapter(bookId, session.chapters[index], textOnly: true);
      final y = anchorId?.startsWith('pdf-y:') == true
          ? double.tryParse(anchorId!.substring(6)) ?? 0
          : 0.0;
      await goToLocator(
        content.pdfPage!.anchorAt(content, bookId, chapterId, y),
      );
      return;
    }
    if ((session.scrolling || !_mode.isOriginal) &&
        session.book.format.supportsOriginalLayout &&
        anchorId?.isNotEmpty == true) {
      final target = await scrollLinkAnchor(index, anchorId!);
      if (target != null) {
        await land(target);
        return;
      }
    }
    final landingTitle = title?.trim();
    final hasTitle = landingTitle?.isNotEmpty == true;
    if (_mode.isOriginal && !session.scrolling) {
      final previous = _tocPresentation;
      if (previous != null && !previous.done.isCompleted) {
        previous.done.complete();
      }
      _tocPresentation = (
        token: ++_tocPresentationToken,
        chapter: index,
        done: Completer<void>(),
      );
      final linkAnchor = anchorId?.isNotEmpty == true ? anchorId : null;
      // 带 #fragment 的目录链接按锚点定位，标题只在这个锚点损坏时兜底；
      // 不带片段的链接表示章节文件首页，不能拿目录名去正文里搜索同名标题。
      final fallbackTitle = linkAnchor == null || !hasTitle
          ? null
          : landingTitle;
      if (index == session.chapterIndex) {
        _requestOriginalJump(0, anchorId: linkAnchor, title: fallbackTitle);
        return;
      }
      _pendingOriginalAnchorId = linkAnchor;
      _pendingOriginalTitle = fallbackTitle;
      if (!await jumpToOriginalChapter(index, fraction: 0)) {
        _tocPresentation = null;
        throw StateError('目录目标未能换章');
      }
      return;
    }
    // 一份 XHTML 内可以有上百个 NCX 锚点。简化正文没有保留 DOM id，
    // 用同名标题块还原稳定 Locator；原书模式再由 Locator 换算章内落点。
    final normalizedTitle = title?.trim();
    // TXT 普通目录项就是章首。只有旧目录补出的章内锚点需要读正文查块。
    final findHeading =
        session.book.format != BookFormat.txt || anchorId?.isNotEmpty == true;
    if (findHeading && normalizedTitle?.isNotEmpty == true) {
      final chapter = session.chapters[index];
      final repository = ref.read(chapterContentRepositoryProvider);
      final sections = session.book.format.usesOriginalWebView
          ? await repository.chapterSections(
              bookId,
              chapter,
              session.book.format,
            )
          : null;
      if (!ref.mounted) return;
      final List<ContentBlock> blocks;
      if (sections is PublicationChapterSections) {
        final id = sections.plan.headings[normalizedTitle];
        blocks = id == null
            ? const []
            : (await sections.readSection(sections.forBlock(id))).blocks;
      } else {
        blocks = (await repository.chapter(bookId, chapter)).blocks;
      }
      if (!ref.mounted) return;
      for (final block in blocks) {
        final text = block.runs.map((run) => run.text).join().trim();
        final txtTarget =
            session.book.format == BookFormat.txt &&
            anchorId == 'gt-txt:${block.id}';
        if ((!txtTarget && block.kind != BlockKind.heading) ||
            text != normalizedTitle) {
          continue;
        }
        await land(
          Locator(
            bookId: bookId,
            contentVersion: session.book.contentVersion,
            chapterId: chapter.id,
            blockId: block.id,
            utf16Offset: 0,
            exact: text.length <= kLocatorExactLimit
                ? text
                : text.substring(0, kLocatorExactLimit),
            resourceHref: chapter.href,
          ),
        );
        return;
      }
    }
    if (index == session.chapterIndex && !session.scrolling) {
      // TXT章题通常只存在章节索引里；点当前章也应回到章首，不能直接忽略。
      await goToLocator(session.layout!.startLocator);
      return;
    }
    await goToChapter(index);
  }
}
