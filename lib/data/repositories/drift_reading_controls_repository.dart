import 'dart:convert';

import '../../domain/repositories/reading_controls_repository.dart';
import '../database/app_database.dart';

class DriftReadingControlsRepository implements ReadingControlsRepository {
  DriftReadingControlsRepository(this.db);
  final AppDatabase db;
  @override
  Future<ReadingControls> load() async {
    final row = await db
        .customSelect(
          "SELECT value_json FROM preferences WHERE scope='global' AND scope_id='global' AND key='readingControls'",
        )
        .getSingleOrNull();
    if (row == null) return const ReadingControls();
    final value =
        jsonDecode(row.read<String>('value_json')) as Map<String, dynamic>;
    final shortcuts = value['desktopShortcuts'];
    return ReadingControls(
      progressStyle: value['progressStyle'] == ReadingProgressStyle.pages.name
          ? ReadingProgressStyle.pages
          : ReadingProgressStyle.percentage,
      keepAwake: value['keepAwake'] == true,
      volumeKeys: value['volumeKeys'] == true,
      swipeUpToExit: value['swipeUpToExit'] == true,
      statusBar: value['statusBar'] != false,
      navigationBar: value['navigationBar'] != false,
      // 旧开关关闭时，保留轻点图片走普通阅读操作的习惯。
      imageViewingGesture: switch (value['imageViewingGesture']) {
        'tap' => ImageViewingGesture.tap,
        'longPress' => ImageViewingGesture.longPress,
        _ when value['imageViewing'] == false => ImageViewingGesture.longPress,
        _ => ImageViewingGesture.tap,
      },
      // 旧数据里的手势同时用于普通书，不能据此推断用户给漫画单独选过轻点。
      archiveImageViewingGesture: value['archiveImageViewingGesture'] == 'tap'
          ? ImageViewingGesture.tap
          : ImageViewingGesture.longPress,
      pdfFixedViewMode:
          (value['pdfFixedViewMode'] ?? value['pdfFixedViewMenu']) == true,
      pageTurnDurationMs: PageTurnTiming.read(value['pageTurnDurationMs']),
      leftTapNextPage: value['leftTapNextPage'] == true,
      desktopEdgeContents: value['desktopEdgeContents'] == true,
      desktopContentsPinned: value['desktopContentsPinned'] == true,
      desktopShortcuts: shortcuts is Map<String, dynamic>
          ? Map.unmodifiable({
              for (final entry in shortcuts.entries)
                if (entry.value case final int keyId) entry.key: keyId,
            })
          : const {},
    );
  }

  @override
  Future<void> save(ReadingControls value) => db.customStatement(
    '''INSERT INTO preferences
    (scope,scope_id,key,value_json,schema_version,updated_at) VALUES('global','global','readingControls',?,1,?)
    ON CONFLICT(scope,scope_id,key) DO UPDATE SET value_json=excluded.value_json,updated_at=excluded.updated_at''',
    [
      jsonEncode({
        'progressStyle': value.progressStyle.name,
        'keepAwake': value.keepAwake,
        'volumeKeys': value.volumeKeys,
        'swipeUpToExit': value.swipeUpToExit,
        'statusBar': value.statusBar,
        'navigationBar': value.navigationBar,
        'imageViewingGesture': value.imageViewingGesture.name,
        'archiveImageViewingGesture': value.archiveImageViewingGesture.name,
        'pdfFixedViewMode': value.pdfFixedViewMode,
        'pageTurnDurationMs': value.pageTurnDurationMs,
        'leftTapNextPage': value.leftTapNextPage,
        'desktopEdgeContents': value.desktopEdgeContents,
        'desktopContentsPinned': value.desktopContentsPinned,
        if (value.desktopShortcuts.isNotEmpty)
          'desktopShortcuts': value.desktopShortcuts,
      }),
      DateTime.now().toUtc().toIso8601String(),
    ],
  );
}
