part of 'reader_session_view_model.dart';

typedef ReaderScanProgress = ({double fraction, bool canRetry});

/// 只增长目录时保留当前版面。当前章节延长时，按可见段落一次性交接新排版。
mixin _SessionContent
    on
        AsyncNotifier<ReaderSession>,
        _ReaderLayoutCoordinator,
        _ReaderScrollPosition,
        _ReaderTocNavigation {
  ContentSession? _input;
  ValueNotifier<ReaderScanProgress?>? _scanProgress;
  void Function()? _retryHandoff;

  /// 仅进度条监听扫描字节数。正文、页码和目录继续只接收已确认的内容变化。
  @override
  ValueListenable<ReaderScanProgress?>? get scanProgress => _scanProgress;
  bool get progressLocked =>
      _scanProgress?.value != null || _input?.current.scanProgress != null;

  /// 操作是按屏幕上的章表作出的。新章表即使已经发布，也得等当前画面完成交接。
  bool confirmsEnd(ReaderSession shown) {
    final snapshot = _input?.current;
    return snapshot == null ||
        (snapshot.endConfirmed &&
            identical(shown.chapters, snapshot.value?.chapters));
  }

  void retryScan() {
    final source = _input;
    if (source != null && source.current.canRetryScan) {
      unawaited(source.prepareIndex());
    } else {
      _retryHandoff?.call();
    }
  }

  void _configureContent(ContentSession source, ReaderSettingsState settings) {
    void apply(ReaderSettingsState value) => source.configureReading(
      pdfOriginal: value.pdfMode,
      followBookDirection: value.settings.writingMode == ReaderWritingMode.book,
    );
    apply(settings);
    ref.listen(readerSettingsProvider(bookId), (before, after) {
      final next = after.value;
      final previous = before?.value;
      if (next != null &&
          (next.pdfMode != previous?.pdfMode ||
              next.settings.writingMode != previous?.settings.writingMode)) {
        apply(next);
      }
    });
  }

  void _bindContent(ContentSession? source) {
    if (source == null) return;
    _input = source;
    final progress = _scanProgress = ValueNotifier<ReaderScanProgress?>(null);
    var revision = 0;
    var closed = false;
    var updating = false;
    var filling = false;

    void syncProgress() {
      if (closed) return;
      final snapshot = source.current;
      final fraction = snapshot.scanProgress;
      if (fraction != null) {
        progress.value = (fraction: fraction, canRetry: snapshot.canRetryScan);
      } else if (progress.value != null &&
          !filling &&
          identical(snapshot.value?.chapters, state.value?.chapters)) {
        // 完整章表和位置都可用后，先把最后一帧画满，再交还普通滑块。
        filling = true;
        progress.value = (fraction: 1.0, canRetry: false);
        SchedulerBinding.instance.endOfFrame.then((_) {
          if (closed) return;
          filling = false;
          if (source.current.scanProgress == null &&
              identical(
                source.current.value?.chapters,
                state.value?.chapters,
              )) {
            progress.value = null;
          }
        });
      }
    }

    syncProgress();
    Future<void> update() async {
      if (closed || updating || !ref.mounted) return;
      // 翻页中先保留正在显示的章表。等落页或手势取消后再取最新目录和锚点。
      if (_turnInProgress) {
        updating = true;
        await _waitForTurn();
        updating = false;
        if (closed || !ref.mounted) return;
      }
      final next = source.current;
      final session = state.value;
      if (session == null || next.revision <= revision) return;
      final catalog = next.value;
      if (catalog == null || catalog.chapters.isEmpty) return;
      revision = next.revision;
      if (identical(catalog.chapters, session.chapters)) return;
      updating = true;
      _retryHandoff = null;
      var retry = false;
      try {
        var point = session.currentAnchor ?? _pendingAnchor;
        var at = catalog.chapters.indexWhere((c) => c.id == session.chapter.id);
        final regrouped = at < 0;
        void Function()? restoreSelection;
        if (regrouped) {
          if (point == null) {
            revision = next.revision - 1;
            return;
          }
          // 旧分段和正式分段可能不是一一对应。先核对原文，再同时替换正文和选区。
          final old = point;
          final selected = ref.read(readerProvider).selection;
          final points = await Future.wait([
            source.resolve(point),
            if (selected != null && selected.start.bookId == bookId) ...[
              source.resolve(selected.start),
              source.resolve(selected.end),
            ],
          ]);
          if (closed ||
              !ref.mounted ||
              source.current.revision != next.revision) {
            return;
          }
          if (!identical(state.value, session)) {
            retry = true;
            return;
          }
          point = points.first;
          at = catalog.chapters.indexWhere((c) => c.id == point?.chapterId);
          if (point == null || at < 0) throw const ReaderFailure('暂时无法恢复原文位置');
          if (_pendingAnchor == old) _pendingAnchor = point;
          if (_titleTarget?.samePosition(old) == true) _titleTarget = point;
          if (selected != null &&
              points.length == 3 &&
              points[1] != null &&
              points[2] != null) {
            restoreSelection = () {
              final reader = ref.read(readerProvider);
              if (identical(reader.selection, selected)) {
                ref
                    .read(readerProvider.notifier)
                    .startSelection(
                      points[1]!,
                      points[2]!,
                      fromMark: reader.selectionFromMark,
                    );
              }
            };
          }
        }
        final current = catalog.chapters[at];
        final snapshot = session.copyWith(
          book: catalog.describe(session.book),
          chapters: catalog.chapters,
          chapterIndex: at,
          scrollAnchor: session.scrolling ? point : null,
          spreadTarget: regrouped ? point : session.spreadTarget,
          pdfAtEnd: session.pdfAtEnd,
        );
        // 校准字数没有改变正文，沿用当前分页、滚动位置和选区。
        final measured =
            session.chapter.estimatedLength && !current.estimatedLength;
        if (!regrouped &&
            (measured ||
                (current.textLength == session.chapter.textLength &&
                    (session.book.format != BookFormat.txt ||
                        current.title == session.chapter.title)))) {
          state = AsyncData(snapshot);
          return;
        }
        if (!session.scrolling && (_options == null || !session.isReady)) {
          revision = next.revision - 1;
          return;
        }
        if (session.scrolling) {
          state = AsyncData(snapshot);
          if (point != null) requestScrollPosition(point);
        } else {
          final committed = await _layoutChapter(
            chapterIndex: at,
            options: _options,
            anchor: point,
            replacement: snapshot,
            keepViewportTarget: true,
            targetFirst: true,
          );
          if (!committed) {
            revision = next.revision - 1;
            retry = !closed && !identical(state.value, session);
            return;
          }
        }
        if (!closed && ref.mounted) restoreSelection?.call();
      } catch (error, stack) {
        if (closed || !ref.mounted) return;
        AppErrors.report(error, stack, operation: '更新章节', notify: false);
        progress.value = (
          fraction: progress.value?.fraction ?? 1.0,
          canRetry: true,
        );
        _retryHandoff = () {
          revision = next.revision - 1;
          unawaited(update());
        };
      } finally {
        updating = false;
        if (retry) revision = next.revision - 1;
        if (!closed && (retry || source.current.revision > next.revision)) {
          scheduleMicrotask(update);
        }
      }
    }

    final sub = source.watch().listen((_) {
      syncProgress();
      if (source.current.revision > revision) unawaited(update());
    });
    listenSelf((before, next) {
      final shown = next.value;
      if (shown == null || closed) return;
      if (!identical(source.current.value?.chapters, shown.chapters)) {
        // 异步翻页或朗读追页可能晚于一次校准，不能让旧章表永久盖住新版。
        if (identical(
          source.current.value?.chapters,
          before?.value?.chapters,
        )) {
          revision = source.current.revision - 1;
        }
        scheduleMicrotask(update);
      } else {
        source.visible(shown.chapterIndex);
        if (before?.value != null &&
            !identical(before?.value?.chapters, shown.chapters)) {
          _scrollAnchors.clear();
          ref.invalidate(bookTocProvider(bookId));
        }
        revision = source.current.revision;
        syncProgress();
      }
    });
    ref.onDispose(() {
      closed = true;
      _input = null;
      _scanProgress = null;
      _retryHandoff = null;
      progress.dispose();
      unawaited(sub.cancel());
    });
  }
}
