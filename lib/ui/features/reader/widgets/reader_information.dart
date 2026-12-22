import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/device_status_providers.dart';
import '../../../../app/di/reading_controls_providers.dart';
import '../../../../domain/models/reading_settings.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/repositories/reading_controls_repository.dart';
import '../../../../domain/services/toc_entry_index.dart';
import '../../../core/theme/reading_theme.dart';
import '../../settings/view_models/settings_view_model.dart';
import '../view_models/reader_session_view_model.dart';
import '../view_models/reader_view_model.dart';
import 'page_information.dart';
import 'book_page_footer.dart';
import 'book_paper.dart';
import 'search_return_bar.dart';

/// 页首与页尾的数据取自该页所在章节，不依赖当前已提交的阅读页。
PageInformation readerInformation(
  BuildContext context,
  WidgetRef ref,
  ReaderSession session,
  ReadingSettings settings,
  ReadingTheme theme,
  int chapterIndex,
  double fraction, {
  ImageSide? imageSide,
  bool showReturnProgress = true,
  bool bookmarked = false,
  int? spreadSide,
  bool simplifiedPage = false,
}) {
  // 系统分钟、校时、电量及恢复前台都会重建信息；正文排版参数不变。
  ref.watch(deviceStatusChangesProvider);
  final now = ref.watch(readerClockProvider)();
  final titles = ref
      .watch(pageProgressTitlesProvider((session.book.id, chapterIndex)))
      .value;
  final chapter = session.chapters[chapterIndex];
  final title = titles == null || titles.isEmpty
      ? chapter.title
      : titles[tocEntryIndexAt(
              titles,
              position:
                  session.scrollArtworkTocProgress ??
                  session.bookProgressAt(chapterIndex, fraction),
              chapterId: chapter.id,
              // 信息行描述当前可见页，不能用全书比例容差提前报下一节。
              allowAnchorTolerance: false,
            )]
            .title;
  final menu = ref.watch(searchMenuAppearanceProvider(session.book.id));
  final pictureBook = session.book.format.isImageArchive;
  final side = switch (imageSide) {
    ImageSide.left => '·左',
    ImageSide.right => '·右',
    null => '',
  };
  final showPages = pictureBook
      ? ref.watch(
              readingControlsProvider.select((v) => v.value?.progressStyle),
            ) ==
            ReadingProgressStyle.pages
      : simplifiedPage && ref.watch(showBookPagesProvider);
  final showNavigationBar =
      ref.watch(readingControlsProvider).value?.navigationBar ?? true;
  return PageInformation(
    externalProgress: !pictureBook && showPages,
    bookmarked: bookmarked,
    darkRibbon: theme.isNight,
    bookEdges: settings.bookEdges,
    paper: theme.background,
    backgroundImage: theme.texture?.image,
    spreadSide: spreadSide,
    spread: settings.spreadEnabled && spreadSide == null,
    fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
    searchMenu: settings.pageTurnEffect == PageTurnEffect.scroll
        ? null
        : (!showReturnProgress ? null : menu),
    chapter: title,
    book: session.book.title,
    progress: pictureBook && showPages
        ? '${chapterIndex + 1}$side/${session.chapters.length}'
        : '${(session.readingProgressAt(chapterIndex, fraction, side: imageSide) * 100).toStringAsFixed(2)}%',
    clock:
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
    battery: ref.watch(batteryLevelProvider).value,
    inset:
        settings.horizontalPadding + (settings.bookEdges ? bookEdgeWidth : 0),
    // 显示导航栏时由外层 SafeArea 消耗占位；隐藏时，Home 手势仍可能让
    // 系统短暂回报底部 padding。它不属于正文，不能触发重排并改写页首位置。
    bottomInset: showNavigationBar ? MediaQuery.paddingOf(context).bottom : 0,
    color: theme.secondary,
    scaler: MediaQuery.textScalerOf(context),
    visible: ref.watch(statusInfoVisibleProvider).value ?? true,
  );
}
