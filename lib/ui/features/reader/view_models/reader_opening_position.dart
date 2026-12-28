part of 'reader_session_view_model.dart';

extension _OpeningPosition on ReaderSessionNotifier {
  /// 从目录选中一张图片时直达该页。已有正式阅读进度时优先使用内容锚点。
  int _openingChapter(int index, int? selected, int? legacyChapter) {
    if (selected != null) {
      _pendingAnchor = null;
      _visualRestore = null;
      _pendingOriginalFraction = 0;
      return selected;
    }
    if (_pendingAnchor == null && legacyChapter != null && legacyChapter > 0) {
      return legacyChapter;
    }
    return index;
  }

  Future<int> _restoreOpeningProgress(
    Book book,
    List<Chapter> chapters,
    int chapterIndex,
  ) async {
    // 上次读到哪里就从哪里继续（设计文档 7.1 reading_positions）
    final stored = await _sessionRef
        .read(readingPositionRepositoryProvider)
        .load(bookId);
    final saved =
        await _sessionRef.read(prepareListeningReaderProvider)(bookId) ??
        stored;
    final locator = saved?.locator == null
        ? null
        : await _sessionRef
              .read(sourcePositionResolverProvider)
              .resolve(saved!.locator, chapters);
    if (saved != null &&
        locator == null &&
        _sessionRef.read(chapterContentRepositoryProvider).session(bookId) !=
            null) {
      throw const ReaderFailure('暂时无法恢复原文位置，阅读记录已保留');
    }
    if (locator != null && locator.contentVersion == book.contentVersion) {
      final current = _sessionRef
          .read(chapterContentRepositoryProvider)
          .session(bookId);
      final resolved = current?.current.value?.chapters ?? chapters;
      final index = resolved.indexWhere((c) => c.id == locator.chapterId);
      if (index >= 0) {
        chapterIndex = index;
        _pendingAnchor = locator;
        final relocated =
            saved!.locator.chapterId != locator.chapterId ||
            current?.current.complete == false ||
            saved.locator.needsRelocation ||
            saved.locator.contentVersion != locator.contentVersion;
        // 只有原文未变的旧视觉记录保留其旧比例。来源更新后已经找到新坐标，
        // 首次确认显示应保存这个新版本，不能再次写回更新前的 Locator 和比例。
        if (saved.source == ReadingPositionSource.visual && !relocated) {
          _visualRestore = saved;
        }
        if (relocated || saved.progressBasis == ReadingProgressBasis.content) {
          _originalExact = locator;
          _pendingOriginalFraction = 0;
        }
        if (saved.source == ReadingPositionSource.listening && !relocated) {
          _listeningRestore = saved;
          _originalExact = locator;
          _pendingOriginalFraction = 0;
        }
        // 未改变原文的旧视觉记录仍用存下来的**进度**恢复：它是上次的页比例。
        // 新内容口径或重新定位成功的记录走上面的精确坐标，不混用两种比例。
        // （页 / 页数），乘页数正好回到原来那一页。若由 Locator 现算，算出来的
        // 是字数比例——图片占版面不计字，比例偏小，落点会退到前一页；而落点
        // 页首又会被存成新位置，于是反复打开一次比一次往回退（用户反馈）。
        final landed =
            saved.source == ReadingPositionSource.listening ||
                relocated ||
                saved.progressBasis == ReadingProgressBasis.content
            ? null
            : ReaderSession.chapterFractionOf(
                saved.progress,
                resolved,
                book,
                index,
              );
        if (landed != null) _pendingOriginalFraction = landed;
      }
    }
    return chapterIndex;
  }
}
