part of '../views/reader_view.dart';

class _ReaderBody extends ConsumerStatefulWidget {
  const _ReaderBody({required this.bookId});

  final String bookId;

  @override
  ConsumerState<_ReaderBody> createState() => _ReaderBodyState();
}

class _ReaderBodyState extends ConsumerState<_ReaderBody> {
  ReaderState? _closingControls;
  Timer? _controlsExitTimer;
  bool _keepOriginal = false;
  bool _swipeExiting = false;
  bool _desktopListeningBusy = false;
  int _desktopPanelRequest = 0;
  final _contentsWorkspace = GlobalKey<DesktopContentsWorkspaceState>();
  final _backgroundImporting = ValueNotifier(false);
  final _paperBars = PaperBarCache();
  String get bookId => widget.bookId;

  Future<void> _openDesktopPanel(ReaderPanel panel) async {
    final request = ++_desktopPanelRequest;
    final workspace = _contentsWorkspace.currentState;
    if (panel == ReaderPanel.contents && workspace?.widget.enabled == true) {
      await workspace!.open();
      return;
    }
    workspace?.cancelPending();
    final vm = ref.read(readerProvider.notifier);
    final previous = ref.read(readerProvider).panel;
    if (previous == panel) {
      vm.closePanel();
      return;
    }
    try {
      await prepareReaderPanel(
        context,
        ProviderScope.containerOf(context),
        bookId,
        panel,
      );
      if (!mounted || request != _desktopPanelRequest) return;
      final current = ref.read(readerProvider);
      if (current.controlsVisible &&
          !current.panelCovered &&
          current.panel == previous) {
        vm.openPanel(panel);
      }
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '打开阅读面板失败');
      if (mounted && request == _desktopPanelRequest) {
        vm.showNotice('面板准备失败，请重试');
      }
    }
  }

  Future<void> _runDesktopShortcut(ReadingShortcutAction action) async {
    try {
      switch (action) {
        case ReadingShortcutAction.contents:
          await _contentsWorkspace.currentState?.toggleContentsShortcut(
            () => _keyboardBodyIsCurrent(ref.read(readerProvider)),
          );
        case ReadingShortcutAction.listening:
          await _toggleDesktopListening();
        case ReadingShortcutAction.automatic:
          final automatic = automaticReadingProvider(bookId);
          if (ref.read(automatic).preparing) return;
          final controller = ref.read(automatic.notifier);
          await (controller.hasSession
              ? controller.discard()
              : controller.start());
        case ReadingShortcutAction.exit:
          _exitFromKeyboard();
        default:
          break;
      }
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: action.label, notify: false);
      if (mounted) {
        ref.read(readerProvider.notifier).showNotice('${action.label}失败，请重试');
      }
    }
  }

  Future<void> _toggleDesktopListening() async {
    if (_desktopListeningBusy || ref.read(pdfModeProvider(bookId))) return;
    _desktopListeningBusy = true;
    // 直接按键时听书面板未打开，命令完成前仍需保留它的 Provider。
    final subscription = ref.listenManual(
      listeningPanelProvider(bookId),
      (_, _) {},
    );
    try {
      await subscription.read().toggle();
    } finally {
      subscription.close();
      _desktopListeningBusy = false;
    }
  }

  Future<void> _exitBySwipe() async {
    if (_swipeExiting) return;
    _swipeExiting = true;
    // 先给一次轻反馈；保存和书架准备仍按正常退出顺序执行。
    unawaited(HapticFeedback.lightImpact());
    try {
      final scrolling =
          ref.read(readerSessionProvider(bookId)).value?.scrolling == true;
      await saveAndLeaveReader(
        context,
        ref,
        bookId,
        source: scrolling ? 'swipe_left' : 'swipe_up',
        details: {'scrolling': scrolling},
      );
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '手势退出阅读失败');
    } finally {
      _swipeExiting = false;
    }
  }

  bool _keyboardBodyIsCurrent(ReaderState state) =>
      !_swipeExiting &&
      ModalRoute.isCurrentOf(context) == true &&
      !ref.read(readingWindowProvider).exiting.value &&
      !ref.read(readerSourceChangeProvider(bookId)) &&
      !state.controlsVisible &&
      state.panel == ReaderPanel.none &&
      state.selection == null &&
      state.note == null;

  void _exitFromKeyboard({String source = 'shortcut'}) {
    if (!_keyboardBodyIsCurrent(ref.read(readerProvider))) return;
    _swipeExiting = true;
    unawaited(
      saveAndLeaveReader(context, ref, bookId, source: source).catchError((
        Object error,
        StackTrace stack,
      ) {
        if (!mounted) return;
        _swipeExiting = false;
        AppErrors.report(error, stack, operation: '用快捷键退出阅读失败');
      }),
    );
  }

  @override
  void initState() {
    super.initState();
    // 分页、滚动与扫描过渡都可能截图，工作区跟随整次阅读，而非某一章。
    unawaited(OriginalHostController.setCaptureEnabled(true));
  }

  @override
  void dispose() {
    ReaderWorkTrace.start('reader.body.dispose', {'bookId': bookId})?.finish();
    _controlsExitTimer?.cancel();
    _backgroundImporting.dispose();
    _paperBars.dispose();
    unawaited(OriginalHostController.setCaptureEnabled(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sourceChanged =
        ref.watch(readerSourceChangeProvider(bookId)) ||
        isSourceChange(ref.watch(readerSessionProvider(bookId)).error);
    ref.listen(readerSessionProvider(bookId), (_, value) {
      if (isSourceChange(value.error)) {
        ref.read(readerSourceChangeProvider(bookId).notifier).markChanged();
      }
    });
    final state = ref.watch(readerProvider);
    final desktop = readerUsesDesktopPanels;
    final controlsPreference = ref.watch(readingControlsProvider);
    final edgePreference = controlsPreference.value;
    final edgeContents =
        desktop &&
        edgePreference?.desktopEdgeContents == true &&
        ref
                .watch(readerSettingsProvider(bookId))
                .value
                ?.layoutMode
                .isOriginal ==
            false &&
        !sourceChanged;
    if (desktop) {
      ref.listen(
        readingControlsProvider.select(
          (value) => value.value?.desktopContentsPinned,
        ),
        (old, next) {
          if (old != null &&
              old != next &&
              ref
                      .read(readerSettingsProvider(bookId))
                      .value
                      ?.layoutMode
                      .isOriginal ==
                  false) {
            ref
                .read(readerSessionProvider(bookId).notifier)
                .rememberSidebarResizePosition();
          }
        },
      );
    }
    final toolPanelOpen =
        !(edgeContents && state.panel == ReaderPanel.contents) &&
        state.panel != ReaderPanel.none &&
        state.panel != ReaderPanel.search &&
        !state.panelCovered;
    // 保持动画任务存活到退出结束；简化排版即使没有原书显示器也要避让。
    ref.listen(readerControlsMotionProvider, (_, _) {});
    ref.listen(readerProvider, (previous, next) {
      if (previous == null) return;
      if (!MediaQuery.disableAnimationsOf(context) &&
          (previous.controlsVisible != next.controlsVisible ||
              previous.panel != next.panel ||
              previous.panelCovered != next.panelCovered)) {
        ReaderWorkTrace.start('reader.controls.change', {
          'visible': next.controlsVisible,
          'panel': next.panel.name,
          'covered': next.panelCovered,
        })?.finish();
        ref
            .read(readerControlsMotionProvider.notifier)
            .begin(
              next.controlsVisible
                  ? readerPanelEnterDuration + readerProgressCollapseDuration
                  : readerPanelExitDuration,
            );
      }
      if (previous.controlsVisible && !next.controlsVisible) {
        _desktopPanelRequest++;
        ref
            .read(readerProgressReturnProvider(bookId).notifier)
            .controlsClosed();
      }
      if (previous.controlsVisible &&
          !next.controlsVisible &&
          next.panel == ReaderPanel.none) {
        _controlsExitTimer?.cancel();
        // 普通控制层和一级面板都保留到滑出结束，不能关闭时直接销毁。
        // 保留原状态，避免工具面板退出中途重新出现进度区。
        if (!MediaQuery.disableAnimationsOf(context)) {
          setState(() => _closingControls = previous);
          _controlsExitTimer = Timer(readerPanelExitDuration, () {
            if (mounted) setState(() => _closingControls = null);
          });
        }
      } else if (next.controlsVisible || next.panel != ReaderPanel.none) {
        _controlsExitTimer?.cancel();
        _closingControls = null;
      }
    });
    final controlsState = state.controlsVisible ? state : _closingControls;
    // 阅读页持有查询，关闭/重开面板仍保留关键词、结果与列表位置。
    ref.watch(bookSearchProvider(bookId));
    ref.watch(bookSearchNavigationProvider(bookId));
    ref.watch(readerProgressReturnProvider(bookId));
    ref.listen(readerSessionProvider(bookId), (previous, next) {
      final beforeSession = previous?.value;
      final afterSession = next.value;
      final before = beforeSession?.currentAnchor;
      final after = afterSession?.currentAnchor;
      // 原书跨章会先清空旧锚点，再回填新章位置，不能只比较两个非空锚点。
      final chapterChanged =
          beforeSession != null &&
          afterSession != null &&
          beforeSession.chapter.id != afterSession.chapter.id;
      final anchorChanged =
          before != null && after != null && !before.samePosition(after);
      if (chapterChanged || anchorChanged) {
        ref.read(readerProgressReturnProvider(bookId).notifier).pageChanged();
        ref.read(bookSearchNavigationProvider(bookId).notifier).dismiss();
      }
    });
    ref.listen(readerProvider.select((s) => s.panel), (previous, next) {
      if (previous == ReaderPanel.search && next != ReaderPanel.search) {
        ref.read(bookSearchProvider(bookId).notifier).close();
      }
    });
    final automatic = ref.watch(automaticReadingProvider(bookId));
    final automaticController = ref.read(
      automaticReadingProvider(bookId).notifier,
    );
    final scrolling =
        ref.watch(readerSessionProvider(bookId)).value?.scrolling == true;
    // 在阅读期间准备并保留索引，避免每次唤出面板先显示文件名再换成章名。
    final progressTitles = ref.watch(progressTitlesProvider(bookId));
    final settingsAsync = ref.watch(readerSettingsProvider(bookId));
    final loaded = settingsAsync.value;
    final session = ref.watch(readerSessionProvider(bookId)).value;
    final showStatusBar =
        ref.watch(readingControlsProvider).value?.statusBar ?? true;
    final showNavigationBar =
        ref.watch(readingControlsProvider).value?.navigationBar ?? true;
    if (ReadingLayoutMode.originalIncluded &&
        loaded?.settings.layoutMode.isOriginal == true &&
        session?.book.format.usesOriginalWebView == true) {
      _keepOriginal = true;
    }
    // 本次阅读用过原书后保留内容对照表；切回原书复用，离开阅读页照常释放。
    if (_keepOriginal && session != null) {
      ref.watch(originalLayoutProvider(bookId));
    }
    // 本书设置还没读出来时先用全局偏好（启动时已读入）：主题不会闪一下默认色；
    // 正文等设置到位再排，避免按全局值排一遍再重排（AGENTS 规则 8）
    final settings =
        loaded ??
        ReaderSettingsState.fromGlobal(
          ref.watch(globalSettingsProvider).value ??
              ref.watch(globalReadingPreferencesProvider),
          dark: ref.watch(appDarkAppearanceProvider),
          format: session?.book.format,
        );
    final theme = settings.theme;
    final usePaperBars =
        defaultTargetPlatform == TargetPlatform.android &&
        (!settings.layoutMode.isOriginal ||
            session?.book.format == BookFormat.txt);
    // 保存当前显示配置快照，框架在构建子面板时抛错也能知道当时阅读方式。
    AppErrors.reporter.context = {
      'layout': settings.settings.layoutMode.name,
      'turnEffect': settings.settings.pageTurnEffect.name,
      'fontFamily': settings.settings.fontFamily,
      'fontSize': settings.settings.fontSize,
      'controls': state.controlsVisible,
      'panel': state.panel.name,
      'landscape': settings.settings.landscape,
      'spread': settings.settings.spreadEnabled,
      'bookEdges': settings.settings.bookEdges,
    };

    final reader = PopScope(
      // 分页和滚动都先保存最终位置，不能在路由已经销毁后读取 Provider。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        ReaderWorkTrace.start('reader.back.system', {
          'bookId': bookId,
          'didPop': didPop,
          'controls': state.controlsVisible,
          'panel': state.panel.name,
          'sourceChanged': sourceChanged,
        })?.finish();
        if (sourceChanged || _swipeExiting) return; // 已有退出流程时不重复保存和返回。
        if (didPop) {
          return;
        }
        if (_contentsWorkspace.currentState case final workspace?) {
          if (await workspace.back() || !context.mounted) return;
        }
        // 返回结束自动任务，包含已暂停的扫描；撤图后再按普通阅读处理下一次返回。
        if (!state.controlsVisible &&
            state.panel == ReaderPanel.none &&
            (automatic.running ||
                automatic.preparing ||
                automaticController.canResume)) {
          await automaticController.discard();
          return;
        }
        if (!state.controlsVisible &&
            state.panel == ReaderPanel.none &&
            state.selection == null &&
            state.note == null) {
          await saveAndLeaveReader(
            context,
            ref,
            bookId,
            source: 'system_back',
            details: {
              'layout': settings.settings.layoutMode.name,
              'scrolling': scrolling,
              'controls': state.controlsVisible,
              'panel': state.panel.name,
            },
          );
          return;
        }
        final vm = ref.read(readerProvider.notifier);
        // 先关笔记面板、再收选区、再收面板，最后才收起控制层（设计文档 4.1）
        if (state.note != null) {
          // 面板里可能还有没保存的想法：交给它自己问一句再关
          vm.requestCloseNoteEditor();
        } else if (state.selection != null) {
          vm.clearSelection();
        } else if (state.panel != ReaderPanel.none) {
          vm.closePanel();
        } else {
          vm.toggleControls();
        }
      },
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : pageFadeDuration,
        color: theme.background,
        child: ReaderPaperBars(
          window: ref.read(readingWindowProvider),
          cache: usePaperBars && (showStatusBar || showNavigationBar)
              ? _paperBars
              : null,
          theme: theme,
          status: showStatusBar,
          navigation: showNavigationBar,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            // 键盘不压缩阅读页：正文与上下信息区都不跟着动，
            // 面板自己按键盘高度让位（ReaderSheet 处理），也不会触发整章重排
            resizeToAvoidBottomInset: false,
            body: _desktopWorkspace(
              desktop,
              edgeContents,
              edgePreference?.desktopContentsPinned == true,
              session?.currentAnchor != null && loaded != null,
              ReaderTurnStateBoundary(
                observeStalls:
                    !settings.settings.layoutMode.isOriginal &&
                    settings.settings.pageTurnEffect != PageTurnEffect.scroll,
                details: {
                  'layout': settings.settings.layoutMode.name,
                  'effect': settings.settings.pageTurnEffect.name,
                  'spread': settings.settings.spreadEnabled,
                  'format': session?.book.format.name,
                  'background':
                      [
                        'solid',
                        'newspaper',
                        'parchment',
                        'boat',
                        'landscape',
                      ].contains(theme.backgroundId)
                      ? theme.backgroundId
                      : 'custom',
                  'backgroundDisposed': theme.texture?.disposed,
                  'controls': state.controlsVisible,
                  'panel': state.panel.name,
                  'selection': state.selection != null,
                  'note': state.note != null,
                  'chapter': session?.chapterIndex,
                  'page': session?.pageIndex,
                  'settingsReady': loaded != null,
                  'sourceChanged': sourceChanged,
                },
                child: Stack(
                  children: [
                    CompletionPromptHost(bookId: bookId),
                    if (!ref.watch(pdfModeProvider(bookId)))
                      BookSearchPageHost(
                        key: ValueKey('search-host-$bookId'),
                        bookId: bookId,
                      ),
                    ReaderContentViewport(
                      settleWindowResize:
                          desktop &&
                          !settings.layoutMode.isOriginal &&
                          settings.settings.pageTurnEffect !=
                              PageTurnEffect.scroll,
                      child: Builder(
                        builder: (context) => ReaderSwipeExitGesture(
                          scrolling: scrolling,
                          enabled:
                              ref
                                      .watch(readingControlsProvider)
                                      .value
                                      ?.swipeUpToExit ==
                                  true &&
                              loaded != null &&
                              session?.currentAnchor != null &&
                              !sourceChanged &&
                              controlsState == null &&
                              state.panel == ReaderPanel.none &&
                              state.selection == null &&
                              state.note == null,
                          canSwipe: () =>
                              !_swipeExiting &&
                              (!ref.read(pdfModeProvider(bookId)) ||
                                  ref
                                      .read(pdfViewportProvider(bookId))
                                      .canUseReadingGestures(
                                        fixedView: ref.read(
                                          pdfFixedViewModeProvider,
                                        ),
                                      )),
                          onExit: _exitBySwipe,
                          child: ReaderBookmarkLayer(
                            bookId: bookId,
                            paper: theme.background,
                            backgroundImage: theme.texture?.image,
                            navigationBar: showNavigationBar,
                            allowPull:
                                !scrolling &&
                                !state.controlsVisible &&
                                state.selection == null &&
                                state.note == null,
                            topInset: showStatusBar
                                ? MediaQuery.paddingOf(context).top
                                : 0,
                            child: _ReadingContent(
                              state: state,
                              bookId: bookId,
                              theme: theme,
                              settings: settings,
                              statusBar: showStatusBar,
                              navigationBar: showNavigationBar,
                              settingsReady:
                                  loaded != null &&
                                  (!desktop ||
                                      edgePreference != null ||
                                      controlsPreference.hasError),
                              sideContents: edgeContents,
                              onDesktopShortcut: (action) =>
                                  unawaited(_runDesktopShortcut(action)),
                              noticeAboveControls:
                                  (desktop ||
                                      controlsState?.panel ==
                                          ReaderPanel.none) &&
                                  state.controlsVisible &&
                                  !progressTitles.isLoading,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (state.panel == ReaderPanel.none &&
                        !state.controlsVisible)
                      SearchReturnBar(
                        bookId: bookId,
                        theme: theme,
                        statusBar: showStatusBar,
                        navigationBar: showNavigationBar,
                        paintMenu: scrolling,
                      ),
                    // 控制层：顶部栏 + 底部工具栏
                    if (controlsState != null) ...[
                      // 控制栏打开时，正文任意空白处只负责收起，不能把点击透传成翻页。
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => ref
                              .read(readerProvider.notifier)
                              .toggleControls(),
                        ),
                      ),
                      if (desktop || controlsState.panel == ReaderPanel.none)
                        _TopBar(
                          visible: state.controlsVisible,
                          coverStatusBar: usePaperBars && showStatusBar,
                          state: controlsState,
                          theme: theme,
                          bookId: bookId,
                          onTool: desktop
                              ? (panel) => unawaited(_openDesktopPanel(panel))
                              : null,
                        ),
                      if (!progressTitles.isLoading)
                        _BottomControls(
                          key: const ValueKey('reader-bottom-controls'),
                          visible: state.controlsVisible,
                          state: controlsState,
                          theme: theme,
                          bookId: bookId,
                        ),
                    ],
                    // 笔记面板：贴在键盘上方的一层，选区留着方便对照着写
                    if (state.note != null) ...[
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => ref
                              .read(readerProvider.notifier)
                              .requestCloseNoteEditor(),
                        ),
                      ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.only(
                            bottom: MediaQuery.viewInsetsOf(context).bottom,
                          ),
                          child: NoteEditorPanel(
                            bookId: bookId,
                            request: state.note!,
                          ),
                        ),
                      ),
                    ],
                    // 子面板和遮罩共用当前阅读主题。
                    if (toolPanelOpen)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: desktop ? readerDesktopHeaderHeight : 0,
                        bottom: desktop
                            ? readerDesktopProgressHeight
                            : readerPanelBottom(context),
                        child: desktop && state.panel == ReaderPanel.brightness
                            ? ValueListenableBuilder<bool>(
                                valueListenable: _backgroundImporting,
                                builder: (context, importing, _) =>
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      // 双击确认选图后可能只收到鼠标的一半手势；
                                      // 只有应用内单独完成的一次空白点击才收起。
                                      onTap: importing
                                          ? null
                                          : () => ref
                                                .read(readerProvider.notifier)
                                                .closePanel(),
                                    ),
                              )
                            : desktop
                            ? Listener(
                                key: const ValueKey(
                                  'windows-reader-panel-dismiss',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onPointerDown: (event) {
                                  if (event.buttons != kPrimaryButton) return;
                                  ref
                                      .read(readerProvider.notifier)
                                      .closePanel();
                                },
                              )
                            : GestureDetector(
                                onTap: () => ref
                                    .read(readerProvider.notifier)
                                    .closePanel(),
                                child: ColoredBox(
                                  color: ReaderSheet.scrimOf(context),
                                ),
                              ),
                      ),
                    Builder(
                      // 桌面浮层会把内部宽度限制为 420。单双列取正文区宽度，
                      // 这里也能拿到固定左侧目录后实际留给正文的空间。
                      builder: (readingContext) => ReaderPanelViewport(
                        child: ReaderPanelMotion(
                          panel: toolPanelOpen ? state.panel : null,
                          delayOpening: !desktop && !state.panelCovered,
                          child: !toolPanelOpen
                              ? null
                              : ReaderPanelSurface(
                                  child: _buildPanel(
                                    ref,
                                    state,
                                    MediaQuery.sizeOf(readingContext).width,
                                  ),
                                ),
                        ),
                      ),
                    ),
                    // 保留已有正文树，更新期间阻止继续翻页或编辑旧正文。
                    if (sourceChanged)
                      Positioned.fill(
                        child: ReaderSourceChangedPage(bookId: bookId),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // 原书排版兼容版沿用原来的 Esc。简化排版和 PDF 的键盘输入统一在正文层处理。
    return desktop &&
            settings.settings.layoutMode.isOriginal &&
            session?.book.format.usesOriginalWebView == true
        ? CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.escape,
                includeRepeats: false,
              ): () =>
                  _exitFromKeyboard(source: 'escape'),
            },
            child: reader,
          )
        : reader;
  }

  Widget _desktopWorkspace(
    bool desktop,
    bool enabled,
    bool pinned,
    bool ready,
    Widget reader,
  ) => desktop
      ? DesktopContentsWorkspace(
          key: _contentsWorkspace,
          bookId: bookId,
          enabled: enabled,
          pinned: pinned,
          ready: ready,
          child: reader,
        )
      : reader;

  Widget _buildPanel(WidgetRef ref, ReaderState state, double readingWidth) {
    switch (state.panel) {
      case ReaderPanel.contents:
        return PanelContents(
          state: state,
          bookId: bookId,
          listFocus: _contentsWorkspace.currentState?.rightShortcutListFocus,
        );
      case ReaderPanel.brightness:
        return PanelBrightness(
          bookId: bookId,
          onBackgroundImportingChanged: readerUsesDesktopPanels
              ? (importing) {
                  if (mounted) _backgroundImporting.value = importing;
                }
              : null,
        );
      case ReaderPanel.typography:
        // 排版模式开关只对 EPUB 显示，面板需要知道本书格式
        return PanelTypography(
          bookId: bookId,
          readingWidth: readingWidth,
          bookFormat: ref
              .watch(readerSessionProvider(bookId))
              .value
              ?.book
              .format,
        );
      case ReaderPanel.tts:
        return PanelTts(bookId: bookId);
      case ReaderPanel.auto:
        return PanelAuto(state: state, bookId: bookId);
      case ReaderPanel.search:
        return const SizedBox.shrink(); // 全文搜索由独立页面承载。
      case ReaderPanel.none:
        return const SizedBox.shrink();
    }
  }
}
