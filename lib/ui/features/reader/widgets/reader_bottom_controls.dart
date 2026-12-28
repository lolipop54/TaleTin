part of '../views/reader_view.dart';

/// 控制层底部块（参考图 03）：
/// 上一章/下一章 → 进度滑块 → 工具栏（目录/亮度/字体/听书/自动阅读）。
class _BottomControls extends ConsumerStatefulWidget {
  const _BottomControls({
    super.key,
    required this.visible,
    required this.state,
    required this.theme,
    required this.bookId,
  });

  final bool visible;
  final ReaderState state;
  final ReadingTheme theme;
  final String bookId;

  @override
  ConsumerState<_BottomControls> createState() => _BottomControlsState();
}

class _BottomControlsState extends ConsumerState<_BottomControls> {
  Timer? _progressTimer;
  bool _showProgress = true;

  @override
  void initState() {
    super.initState();
    _showProgress = widget.state.panel == ReaderPanel.none;
  }

  @override
  void didUpdateWidget(_BottomControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (readerUsesDesktopPanels ||
        oldWidget.state.panel == widget.state.panel) {
      return;
    }
    _progressTimer?.cancel();
    if (widget.state.panel != ReaderPanel.none) {
      _showProgress = false;
    } else if (MediaQuery.disableAnimationsOf(context)) {
      _showProgress = true;
    } else {
      // 主面板完全落回工具栏之后，再恢复上一章、进度和章名，避免相互穿过。
      _progressTimer = Timer(readerPanelExitDuration, () {
        if (mounted) setState(() => _showProgress = true);
      });
    }
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    super.dispose();
  }

  double? _dragProgress;
  String? _lastTitle;
  ReaderSession? _lastPositionedSession;
  int _seekVersion = 0;
  bool _openingPanel = false;

  /// 选项与列表先准备，再一次显示面板，避免打开后空态变列表。
  Future<void> _openPanel(ReaderPanel panel) async {
    if (_openingPanel) return;
    _openingPanel = true;
    try {
      await prepareReaderPanel(
        context,
        ProviderScope.containerOf(context),
        widget.bookId,
        panel,
      );
      if (mounted) ref.read(readerProvider.notifier).openPanel(panel);
    } catch (appError, appStack) {
      AppErrors.report(appError, appStack, operation: '打开阅读面板失败');
      if (mounted) ref.read(readerProvider.notifier).showNotice('面板准备失败，请重试');
    } finally {
      _openingPanel = false;
    }
  }

  /// 换章请求还在路上：连点两次「下一章」不应该跳两章
  bool _chapterNavPending = false;

  /// 上一次按「上一章 / 下一章」落到的目录条目序号。
  ///
  /// 目录条目的进度是「章内字数」口径，而原书模式的上报位置是版面比例口径，
  /// 两者天然差 0.1%–0.4%（字数里每块带一个分隔符，版面没有）：靠位置反推
  /// 「现在在哪一条」会偶尔退回上一条，表现就是点一次跳过去、再点不动。
  /// 落点是按钮自己定的，记下来最稳；阅读位置改变后不再使用这次记录。
  int? _lastNavEntry;
  Locator? _lastNavPosition;

  // 一页可包含多个目录标题，刚跳到哪一项就从哪一项继续。
  // 真正翻页或从其它入口跳转后，旧条目不再压住新的阅读位置。
  int? _rememberedEntry(ReaderSession? session) =>
      _chapterNavPending ||
          (_lastNavPosition != null &&
              session?.currentAnchor?.samePosition(_lastNavPosition!) == true)
      ? _lastNavEntry
      : null;

  /// 上一章 / 下一章按**目录条目**走。
  ///
  /// 一个 XHTML 里可能装着一百章（NCX 的多个锚点指向同一个章节文件），
  /// 按章节文件走会一步跨过整本正文：点「下一章」走到这本书的正文文件后就没得
  /// 走了，看起来像点不动。这里用滑块下方章名同一份目录索引，取当前位置的
  /// 下一条/上一条：章内条目交给目录跳转（原书模式用锚点），跨出本章才换章。
  Future<void> _goToAdjacentChapter(int delta) async {
    if (_chapterNavPending) return;
    final service = ref.read(listeningServiceProvider);
    final speech = service.snapshot;
    if (speech.bookId == widget.bookId &&
        speech.hasSession &&
        speech.followReading) {
      _chapterNavPending = true;
      try {
        await ref
            .read(readerProgressReturnProvider(widget.bookId).notifier)
            .transition(
              () => ref
                  .read(listeningPanelProvider(widget.bookId))
                  .chapter(delta),
            );
      } finally {
        _chapterNavPending = false;
      }
      return;
    }
    final session = ref.read(readerSessionProvider(widget.bookId)).value;
    if (session == null) return;
    final remembered = _rememberedEntry(session);
    _chapterNavPending = true;
    try {
      final entries = await ref.read(
        progressTitlesProvider(widget.bookId).future,
      );
      if (!mounted || entries.isEmpty) return;
      // 当前位置对应的条目：用内容文本位置比（与目录索引同一口径）
      final current = tocEntryIndexAt(
        entries,
        position: session.tocContentProgress,
        chapterId: session.chapter.id,
        remembered: remembered,
      );
      final next = current + delta;
      if (next < 0 || next >= entries.length) {
        final reader = ref.read(readerSessionProvider(widget.bookId).notifier);
        if (delta > 0 && !reader.confirmsEnd(session)) {
          reader.retryScan();
          return;
        }
        ref
            .read(readerProvider.notifier)
            .showNotice(delta > 0 ? '已经是最后一章了' : '已经是第一章了');
        return;
      }
      final entry = entries[next];
      if (const bool.fromEnvironment('GT_TRACE_CHAPTER_NAV')) {
        debugPrint(
          'CHAPTER_NAV current=$current remembered=$remembered '
          'position=${session.contentProgress} target=$next '
          'title=${entry.title} anchor=${entry.anchorId} progress=${entry.progress}',
        );
      }
      final previousEntry = _lastNavEntry;
      _lastNavEntry = next;
      try {
        final notifier = ref.read(
          readerSessionProvider(widget.bookId).notifier,
        );
        Future<void> jump() async {
          await notifier.goToChapterFromToc(
            entry.chapterId,
            title: entry.title,
            anchorId: entry.anchorId,
            rememberReturn: false,
          );
          await notifier.waitForTocPosition();
        }

        final hold = notifier.usesOriginalWebView && !session.scrolling
            ? ref
                  .read(originalLayoutProvider(widget.bookId))
                  .value
                  ?.holdPageDuringJump
            : null;
        await ref
            .read(readerProgressReturnProvider(widget.bookId).notifier)
            .transition(() async {
              if (hold == null) {
                await jump();
              } else {
                await hold(jump);
              }
            });
        // 用户可能已在换章收尾期间退出；迟到的完成回调不再读取旧页面的 ref。
        if (!mounted) return;
        _lastNavPosition = ref
            .read(readerSessionProvider(widget.bookId))
            .value
            ?.currentAnchor;
      } catch (_) {
        _lastNavEntry = previousEntry;
        rethrow;
      }
    } catch (appError, appStack) {
      if (!mounted) return;
      AppErrors.report(appError, appStack, operation: '切换章节失败');
      if (mounted) {
        ref.read(readerProvider.notifier).showNotice('换章未完成，请重试');
      }
    } finally {
      _chapterNavPending = false;
    }
  }

  /// 落点没变化时显示按钮刚选中的条目，否则按当前内容位置查询。
  int _titleIndex(
    List<TocProgressEntry> entries,
    double position, {
    String? chapterId,
  }) => tocEntryIndexAt(
    entries,
    position: position,
    chapterId: chapterId,
    remembered: chapterId == null
        ? null
        : _rememberedEntry(
            ref.read(readerSessionProvider(widget.bookId)).value,
          ),
  );

  Future<void> _seek(double value) async {
    final notifier = ref.read(readerSessionProvider(widget.bookId).notifier);
    if (notifier.progressLocked) return;
    final version = ++_seekVersion;
    // 直接记录真实滑块提交，不用自动化入口的耗时替代用户操作。
    final current = readerWorkTraceEnabled
        ? ref.read(readerSessionProvider(widget.bookId)).value
        : null;
    final settings = readerWorkTraceEnabled
        ? ref.read(readerSettingsProvider(widget.bookId)).value?.settings
        : null;
    final trace = !readerWorkTraceEnabled
        ? null
        : ReaderWorkTrace.start('reader.progress.user', {
            'bookId': widget.bookId,
            'request': version,
            'target': value,
            'fromChapter': current?.chapterIndex,
            'fromProgress': current?.bookProgress,
            'scrolling': current?.scrolling,
            'fontFamily': settings?.fontFamily,
            'originalFont': settings?.useOriginalFont,
            'fontSize': settings?.fontSize,
            'fontWeight': settings?.fontWeight,
            'lineHeight': settings?.lineHeight,
            'paragraphGap': settings?.paragraphGapEm,
          });
    var status = 'ok';
    try {
      final hold =
          notifier.usesOriginalWebView &&
              ref.read(readerSessionProvider(widget.bookId)).value?.scrolling !=
                  true
          ? ref
                .read(originalLayoutProvider(widget.bookId))
                .value
                ?.holdPageDuringJump
          : null;
      Future<void> jump() async {
        if (!mounted || version != _seekVersion || notifier.progressLocked) {
          return;
        }
        _lastNavEntry = null;
        await notifier.goToProgress(value, waitForOriginal: true);
      }

      await ref.read(readerProgressReturnProvider(widget.bookId).notifier).seek(
        () async {
          if (hold == null) {
            await jump();
          } else {
            await hold(jump);
          }
        },
      );
    } catch (appError, appStack) {
      AppErrors.report(appError, appStack, operation: '跳转进度失败');
      status = 'error';
      if (mounted && version == _seekVersion) {
        ref.read(readerProvider.notifier).showNotice('进度跳转未完成，请重试');
      }
    } finally {
      if (mounted && version == _seekVersion) {
        setState(() => _dragProgress = null);
      }
      trace?.finish(status: version == _seekVersion ? status : 'superseded');
    }
  }

  Widget _progressSlider(double progress, {required bool ready}) {
    final reader = ref.read(readerSessionProvider(widget.bookId).notifier);
    Widget slider() => SettingsSlider(
      trackThickness: GtSliderSize.trackThicknessSmall,
      thumbRadius: GtSliderSize.thumbRadiusSmall,
      label: '',
      compact: true,
      showNumber: false,
      disableWhileSaving: false,
      backgroundColor: widget.theme.background,
      value: progress.clamp(0.0, 1.0),
      min: 0,
      max: 1,
      divisions: 10000,
      format: (v) => '${(v * 100).toStringAsFixed(2)}%',
      onPreview: (v) {
        if (v != null && !reader.progressLocked) {
          ref
              .read(readerProgressReturnProvider(widget.bookId).notifier)
              .beginSlider();
          setState(() {
            _seekVersion++;
            _dragProgress = v;
          });
        }
      },
      save: ready ? _seek : null,
    );
    final scan = reader.scanProgress;
    if (scan == null) return slider();
    return ValueListenableBuilder<ReaderScanProgress?>(
      valueListenable: scan,
      builder: (context, value, _) {
        if (value == null) return slider();
        // 扫描期间不创建 Slider，键盘、读屏和点击都没有调整阅读位置的入口。
        return Semantics(
          label: value.canRetry ? '重新扫描' : '扫描进度',
          value: '${(value.fraction * 100).floor()}%',
          child: GestureDetector(
            key: const ValueKey('reader-scan-progress'),
            behavior: HitTestBehavior.opaque,
            onTap: value.canRetry ? reader.retryScan : null,
            child: SizedBox(
              height: SettingsSliderTrack.heightFor(
                GtSliderSize.thumbRadiusSmall,
              ),
              child: Center(
                child: SizedBox(
                  height: GtSliderSize.trackThicknessSmall,
                  child: SettingsSliderTrack(
                    thickness: GtSliderSize.trackThicknessSmall,
                    backgroundColor: widget.theme.background,
                    fraction: value.fraction,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final bookId = widget.bookId;
    final returnState = ref.watch(readerProgressReturnProvider(bookId));
    final dividerColor = theme.secondary.withValues(alpha: 0.18);
    final current = ref.watch(readerSessionProvider(bookId)).value;
    final original = ref
        .read(readerSessionProvider(bookId).notifier)
        .layoutMode
        .isOriginal;
    // 换章会先清空原书位置；目标页回报前沿用已显示的位置，不能把等待当成 0%。
    final positioned =
        current != null &&
        (current.scrolling
            ? current.isReady
            : original
            ? current.isOriginal
            : current.isReady &&
                  current.layout?.chapterId == current.chapter.id);
    if (positioned) _lastPositionedSession = current;
    final session = positioned ? current : _lastPositionedSession ?? current;
    // 拖动值只用于面板反馈，不等待分页/位置回报，也不连续重载正文。
    var visibleProgress = session?.readingProgress ?? 0.0;
    if (session != null &&
        session.book.format.isImageArchive &&
        session.usesSimplifiedSpread) {
      final shown = ref.watch(visibleSpreadProvider(widget.bookId));
      if (spreadShowsSession(shown, session)) {
        final last = ref
            .watch(readerSettingsProvider(widget.bookId))
            .value
            ?.pictures
            ?.index
            .byId[shown.last.layout.chapterId];
        if (last != null) visibleProgress = session.readingProgressAt(last, 0);
      }
    }
    final progress = _dragProgress ?? visibleProgress;
    // 章名查询与换章同一口径：拖动时用滑块值（它就是要落到的位置），
    // 其余用内容文本位置
    final position = _dragProgress ?? session?.tocContentProgress ?? 0;
    final titles = ref.watch(progressTitlesProvider(bookId));
    final entries = titles.value;
    final resolvedTitle = entries == null || entries.isEmpty
        ? session?.chapter.title ?? ''
        : entries[_titleIndex(
                entries,
                position,
                chapterId: _dragProgress == null ? session?.chapter.id : null,
              )]
              .title;
    // 进度条可按章节权重跳转，目录标题后到时不能让手指失去滑块。
    final title =
        titles.isLoading && _lastTitle != null && _dragProgress == null
        ? _lastTitle!
        : resolvedTitle;
    if (!titles.isLoading && _dragProgress == null) _lastTitle = resolvedTitle;
    final progressReady = session != null && session.chapters.isNotEmpty;
    final showReturn = returnState.fromSlider && returnState.origin != null;
    final returnButton = showReturn
        ? ProgressReturnButton(
            colors: theme.controlsColors,
            busy: returnState.busy,
            onPressed: () => ref
                .read(readerProgressReturnProvider(bookId).notifier)
                .returnToOrigin(),
          )
        : null;
    // 进度条按钮在截图之外，原位置恢复后与正文一起淡出。
    Widget returnSlot(EdgeInsets padding) => AnimatedSwitcher(
      duration: Duration.zero,
      reverseDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : pageFadeDuration,
      child: returnButton == null
          ? null
          : Padding(padding: padding, child: returnButton),
    );
    if (readerUsesDesktopPanels) {
      return Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: ReaderControlsEntrance(
          visible: widget.visible,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.state.notice case final notice? when widget.visible)
                IgnorePointer(
                  child: _ReaderNotice(
                    key: ValueKey(widget.state.noticeToken),
                    text: notice,
                  ),
                ),
              returnSlot(const EdgeInsets.only(bottom: 8)),
              DesktopReaderProgress(
                key: const ValueKey('windows-reader-progress'),
                theme: theme,
                chapter: title,
                progress: progress,
                slider: _progressSlider(progress, ready: progressReady),
                onPrevious: () => unawaited(_goToAdjacentChapter(-1)),
                onNext: () => unawaited(_goToAdjacentChapter(1)),
              ),
            ],
          ),
        ),
      );
    }
    // 每个开关只管自己那一侧：显示底部导航栏时，导航栏所在的边留白；
    // 隐藏后那一边归零，面板底色和内容直接贴到屏幕边缘。
    final bars = ref.watch(readingControlsProvider).value;
    final showStatusBar = bars?.statusBar ?? true;
    final showNavigationBar = bars?.navigationBar ?? true;
    final window = ref.read(readingWindowProvider);
    return ValueListenableBuilder<ReadingBarInsets?>(
      valueListenable: window.barInsets,
      builder: (context, native, _) {
        final insets = readerControlInsets(
          context,
          native,
          statusBar: showStatusBar,
          navigationBar: showNavigationBar,
        );
        final horizontal = EdgeInsets.only(
          left: insets.left,
          right: insets.right,
        );
        return Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: ReaderControlsEntrance(
            visible: widget.visible,
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.visible &&
                    widget.state.panel == ReaderPanel.none &&
                    widget.state.notice != null)
                  Padding(
                    padding: horizontal.copyWith(bottom: GtSpacing.s2),
                    child: IgnorePointer(
                      child: _ReaderNotice(
                        key: ValueKey(widget.state.noticeToken),
                        text: widget.state.notice!,
                      ),
                    ),
                  ),
                if (_showProgress) returnSlot(horizontal.copyWith(bottom: 12)),
                Container(
                  // 安全区只给按钮让位，面板底色仍需遮住边缘的阅读信息。
                  color: theme.background,
                  padding: horizontal.copyWith(bottom: insets.bottom),
                  child: Column(
                    key: const ValueKey('reader-bottom-controls-surface'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ProgressReveal(
                        reducedMotion: MediaQuery.disableAnimationsOf(context),
                        alignment: Alignment.bottomCenter,
                        child: !_showProgress
                            ? const SizedBox(width: double.infinity)
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // 正文与控制条之间的分隔线（参考图 03）
                                  Container(height: 1, color: dividerColor),
                                  SizedBox(
                                    height: 44,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      child: Row(
                                        children: [
                                          _ChapterNavButton(
                                            label: '上一章',
                                            icon: GtIcons.chevronLeft,
                                            color: theme,
                                            onTap: () => unawaited(
                                              _goToAdjacentChapter(-1),
                                            ),
                                          ),
                                          const Spacer(),
                                          _ChapterNavButton(
                                            label: '下一章',
                                            icon: GtIcons.chevronRight,
                                            color: theme,
                                            onTap: () => unawaited(
                                              _goToAdjacentChapter(1),
                                            ),
                                            iconFirst: false,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    child: _progressSlider(
                                      progress,
                                      ready: progressReady,
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 2,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            title,
                                            style: GtText.caption(
                                              theme.secondary,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          '${(progress * 100).toStringAsFixed(2)}%',
                                          style: GtText.caption(
                                            theme.secondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: GtSpacing.s3),
                                ],
                              ),
                      ),
                      ReaderToolbar(
                        showListening: ref.watch(textToolsProvider(bookId)),
                        theme: theme,
                        onSelect: (panel) => unawaited(_openPanel(panel)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 减少动态效果时直接换高度，避免零时长 AnimatedSize 在布局期间重入。
class _ProgressReveal extends StatelessWidget {
  const _ProgressReveal({
    required this.reducedMotion,
    required this.alignment,
    required this.child,
  });
  final bool reducedMotion;
  final AlignmentGeometry alignment;
  final Widget child;
  @override
  Widget build(BuildContext context) => reducedMotion
      ? child
      : AnimatedSize(
          duration: readerProgressCollapseDuration,
          alignment: alignment,
          child: child,
        );
}

/// 上一章 / 下一章 按钮。
class _ChapterNavButton extends StatelessWidget {
  const _ChapterNavButton({
    required this.label,
    required this.icon,
    required this.onTap,
    required this.color,
    this.iconFirst = true,
  });

  final String label;
  final String icon;
  final VoidCallback onTap;
  final ReadingTheme color;
  final bool iconFirst;

  @override
  Widget build(BuildContext context) {
    return GtButton.raw(
      onPressed: onTap,
      borderRadius: BorderRadius.circular(GtRadius.control),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: GtSpacing.s2,
          vertical: GtSpacing.s2,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (iconFirst) ...[
              GtIcon(icon, size: 18, color: color.secondary),
              const SizedBox(width: GtSpacing.s1),
            ],
            Text(
              label,
              style: GtText.caption(color.secondary).copyWith(fontSize: 13),
            ),
            if (!iconFirst) ...[
              const SizedBox(width: GtSpacing.s1),
              GtIcon(icon, size: 18, color: color.secondary),
            ],
          ],
        ),
      ),
    );
  }
}
