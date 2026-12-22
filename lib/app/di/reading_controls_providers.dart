import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/repositories/reading_controls_repository.dart';
import '../../data/repositories/drift_reading_controls_repository.dart';
import '../../data/services/book_page_counter.dart';
import 'app_providers.dart';

final readingControlsRepositoryProvider = Provider<ReadingControlsRepository>(
  (ref) => DriftReadingControlsRepository(ref.watch(appDatabaseProvider)),
);
final readingControlsProvider =
    AsyncNotifierProvider<ReadingControlsNotifier, ReadingControls>(
      ReadingControlsNotifier.new,
    );
final pdfFixedViewModeProvider = readingControlsProvider.select(
  (state) => state.value?.pdfFixedViewMode ?? false,
);
final pageTurnDurationProvider = readingControlsProvider.select(
  (state) => state.value?.pageTurnDurationMs ?? PageTurnTiming.defaultMs,
);
// 旧版 Windows 可能保存过开启值，电脑翻页仍使用默认分区。
final leftTapNextPageProvider = readingControlsProvider.select(
  (state) =>
      defaultTargetPlatform == TargetPlatform.android &&
      (state.value?.leftTapNextPage ?? false),
);
final imageViewingGestureProvider = readingControlsProvider.select(
  (state) => state.value?.imageViewingGesture ?? ImageViewingGesture.tap,
);

final archiveImageViewingGestureProvider = readingControlsProvider.select(
  (state) => (state.value ?? const ReadingControls()).archiveImageViewingGesture,
);

/// 只有装配了原生宿主的阅读窗口才能启动无界面进程。
final bookPageCounterFactoryProvider = Provider<BookPageCounter Function()?>(
  (ref) => null,
);

class ReadingControlsNotifier extends AsyncNotifier<ReadingControls> {
  Future<void> _writing = Future.value();
  @override
  Future<ReadingControls> build() =>
      ref.watch(readingControlsRepositoryProvider).load();
  Future<void> change({
    bool? awake,
    bool? keys,
    bool? swipeUpToExit,
    bool? statusBar,
    bool? navigationBar,
    ImageViewingGesture? imageViewingGesture,
    ImageViewingGesture? archiveImageViewingGesture,
    bool? pdfFixedViewMode,
    ReadingProgressStyle? progressStyle,
    int? pageTurnDurationMs,
    bool? leftTapNextPage,
    bool? desktopEdgeContents,
    bool? desktopContentsPinned,
    Map<String, int> Function(Map<String, int>)? updateDesktopShortcuts,
  }) {
    final next = _writing.then((_) async {
      final repo = ref.read(readingControlsRepositoryProvider);
      final old = await repo.load();
      final value = ReadingControls(
        progressStyle: progressStyle ?? old.progressStyle,
        keepAwake: awake ?? old.keepAwake,
        volumeKeys: keys ?? old.volumeKeys,
        swipeUpToExit: swipeUpToExit ?? old.swipeUpToExit,
        statusBar: statusBar ?? old.statusBar,
        navigationBar: navigationBar ?? old.navigationBar,
        imageViewingGesture: imageViewingGesture ?? old.imageViewingGesture,
        archiveImageViewingGesture:
            archiveImageViewingGesture ?? old.archiveImageViewingGesture,
        pdfFixedViewMode: pdfFixedViewMode ?? old.pdfFixedViewMode,
        pageTurnDurationMs: PageTurnTiming.read(
          pageTurnDurationMs ?? old.pageTurnDurationMs,
        ),
        leftTapNextPage: leftTapNextPage ?? old.leftTapNextPage,
        desktopEdgeContents: desktopEdgeContents ?? old.desktopEdgeContents,
        desktopContentsPinned: (desktopEdgeContents ?? old.desktopEdgeContents) &&
            (desktopContentsPinned ?? old.desktopContentsPinned),
        desktopShortcuts: updateDesktopShortcuts == null
            ? old.desktopShortcuts
            : Map.unmodifiable(updateDesktopShortcuts(old.desktopShortcuts)),
      );
      await repo.save(value);
      if (ref.mounted) state = AsyncData(value);
    });
    _writing = next.catchError((Object _) {});
    return next;
  }
}
