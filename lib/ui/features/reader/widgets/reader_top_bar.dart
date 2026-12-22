part of '../views/reader_view.dart';

/// 控制层顶部栏：返回、书名、书签、搜索和标记已读。
class _TopBar extends ConsumerWidget {
  const _TopBar({
    required this.visible,
    required this.coverStatusBar,
    required this.state,
    required this.theme,
    required this.bookId,
    this.onTool,
  });

  final bool visible;
  final bool coverStatusBar;
  final ReaderState state;
  final ReadingTheme theme;
  final String bookId;
  final ValueChanged<ReaderPanel>? onTool;

  Widget _actionButton(
    String tooltip, {
    required VoidCallback? onPressed,
    required Widget icon,
    bool mobileTooltip = true,
  }) => onTool != null
      ? DesktopReaderActionButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: icon,
        )
      : GtButton.icon(
          style: GtButton.compactIconStyle,
          tooltip: mobileTooltip ? tooltip : null,
          onPressed: onPressed,
          icon: icon,
        );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(readerSessionProvider(bookId)).value;
    final anchor = session?.currentAnchor;
    final hasBookmark = ref.watch(currentBookmarkProvider(bookId)) != null;
    final bookFinished = ref.watch(
      bookCompletionsProvider.select(
        (records) =>
            records.value?.any(
              (record) => record.bookId == bookId && record.active,
            ) ??
            false,
      ),
    );
    // 每个开关只管自己那一侧：显示顶部状态栏时，状态栏所在的边留白；
    // 隐藏后那一边（含横屏同一侧的挖孔）一起归零，内容直接贴到屏幕边缘。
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
        // 标题栏的底色可以画到状态栏和挖孔后面，按钮仍避开它们。
        // 横屏三键导航有自己的底色，在标题栏外单独留出这一侧。
        final outside = coverStatusBar
            ? readerControlInsets(
                context,
                native,
                statusBar: false,
                navigationBar: showNavigationBar,
              )
            : insets;
        final toolbarHeight = onTool == null
            ? GtSize.appBarHeight
            : readerDesktopHeaderHeight;
        final horizontal = onTool == null ? 0.0 : 12.0;
        final inside = insets - outside;
        final surface = Container(
          key: const ValueKey('reader-top-bar-surface'),
          decoration: BoxDecoration(
            color: theme.background,
            border: onTool == null
                ? null
                : Border(
                    bottom: BorderSide(
                      color: theme.secondary.withValues(alpha: .20),
                      width: readerDesktopHeaderBottomBorder,
                    ),
                  ),
          ),
          padding: inside + EdgeInsets.symmetric(horizontal: horizontal),
          height: toolbarHeight + inside.top,
          child: LayoutBuilder(
            builder: (_, bounds) {
              final row = Row(
                children: [
                  GtButton.icon(
                    tooltip: onTool == null ? null : '返回书架',
                    showTooltipOnWindows: false,
                    onPressed: () async {
                      final trace = ReaderWorkTrace.start(
                        'reader.exit.top_button',
                        {
                          'bookId': bookId,
                          'controls': state.controlsVisible,
                          'panel': state.panel.name,
                          'scrolling': session?.scrolling,
                          'layout': ref
                              .read(readerSettingsProvider(bookId))
                              .value
                              ?.settings
                              .layoutMode
                              .name,
                        },
                      );
                      var status = 'ok';
                      try {
                        // 只给原来的每次等待加起止日志，保留原有顺序和 finally。
                        try {
                          await traceReaderWork(
                            'reader.exit.top.statistics',
                            () => ref
                                .read(readingStatisticsServiceProvider)
                                .leaveVisual(),
                          );
                          await traceReaderWork(
                            'reader.exit.top.auto_pause',
                            () => ref
                                .read(automaticReadingProvider(bookId).notifier)
                                .pause(),
                          );
                          await traceReaderWork(
                            'reader.exit.top.position',
                            () => ref
                                .read(readerSessionProvider(bookId).notifier)
                                .flushPendingPosition(),
                          );
                        } finally {
                          await traceReaderWork(
                            'reader.exit.top.settings',
                            () => ref
                                .read(readerSettingsProvider(bookId).notifier)
                                .pendingWrites,
                          );
                          if (context.mounted) {
                            await traceReaderWork(
                              'reader.exit.top.shelf',
                              () => prepareShelfReturnForExit(ref),
                            );
                            if (context.mounted) {
                              trace?.mark('route_pop_requested');
                              leaveReaderPage(context);
                              trace?.mark('route_pop_returned');
                            } else {
                              status = 'unmounted_before_pop';
                            }
                          } else {
                            status = 'unmounted_before_shelf';
                          }
                        }
                      } catch (error, appStack) {
                        AppErrors.report(error, appStack, operation: '退出阅读失败');
                        status = error.runtimeType.toString();
                        rethrow;
                      } finally {
                        trace?.finish(status: status);
                      }
                    },
                    icon: GtIcon(
                      GtIcons.arrowBack,
                      size: 20,
                      color: theme.primary,
                    ),
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        session?.book.title ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GtText.body(
                          theme.primary,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                  // 三个操作共用紧凑触摸范围与 24dp 图标。
                  _actionButton(
                    hasBookmark ? '移除书签' : '添加书签',
                    mobileTooltip: false,
                    onPressed: anchor == null
                        ? null
                        : () => toggleReaderBookmark(ref, bookId),
                    icon: GtIcon(
                      hasBookmark ? GtIcons.bookmarkFilled : GtIcons.bookmark,
                      size: 24,
                      color: hasBookmark
                          ? bookmarkColor(theme.isNight)
                          : theme.primary,
                    ),
                  ),
                  if (ref.watch(textToolsProvider(bookId)))
                    _actionButton(
                      '全文搜索',
                      onPressed: () async {
                        await ref
                            .read(bookSearchNavigationProvider(bookId).notifier)
                            .open();
                      },
                      icon: GtIcon(
                        GtIcons.readerSearch,
                        size: 24,
                        color: theme.primary,
                      ),
                    ),
                  _actionButton(
                    '标记或撤销已读',
                    onPressed: () =>
                        confirmBookCompletion(context, ref, bookId),
                    // SVG 的主题色只替换纸张和勾的已读色，保留勾周围的白边。
                    icon: bookFinished
                        ? SvgPicture.asset(
                            'assets/icons/document-check-filled.svg',
                            width: 24,
                            height: 24,
                            theme: SvgTheme(
                              currentColor: theme.isNight
                                  ? GtPalette.completedDark
                                  : GtPalette.completed,
                            ),
                          )
                        : GtIcon(
                            GtIcons.documentCheck,
                            size: 24,
                            color: theme.primary,
                          ),
                  ),
                  if (onTool != null) ...[
                    const SizedBox(width: 8),
                    ReaderToolbar(
                      theme: theme,
                      showListening: ref.watch(textToolsProvider(bookId)),
                      selected: state.panel,
                      onSelect: onTool,
                    ),
                  ],
                ],
              );
              if (bounds.maxWidth >= 390 ||
                  DesktopReaderRegion.of(context)?.pinned != true) {
                return row;
              }
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(width: 390, child: row),
              );
            },
          ),
        );
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ReaderControlsEntrance(
            top: true,
            visible: visible,
            child: Padding(
              padding: EdgeInsets.only(
                left: outside.left,
                top: outside.top,
                right: outside.right,
              ),
              child: coverStatusBar
                  ? AnnotatedRegion<SystemUiOverlayStyle>(
                      value: SystemUiOverlayStyle(
                        statusBarColor: theme.background,
                        statusBarIconBrightness: theme.isNight
                            ? Brightness.light
                            : Brightness.dark,
                        systemStatusBarContrastEnforced: false,
                      ),
                      child: surface,
                    )
                  : surface,
            ),
          ),
        );
      },
    );
  }
}
