import 'reader_link_ink.dart';
import 'scroll_text_pictures.dart';

import 'dart:ui' as ui;

import '../../../../core/diagnostics/reader_work_trace.dart';

import '../../../../engine/layout/chapter_layout.dart';
import '../../../core/theme/reading_theme.dart';
import 'book_shadow_paint.dart';
import 'reader_text_painter.dart';

/// 翻页保留最近三页。连续滚动可能同时看到多段，按文字指令的实际大小淘汰。
/// 图片、书签、选区和信息行仍实时绘制；排版对象或正文颜色变更即另建结果。
class PageTextCache {
  PageTextCache();
  PageTextCache.forScroll() : _scroll = ScrollTextPictures();

  ScrollTextPictures? _scroll;
  set continuous(bool value) {
    if (value == (_scroll != null)) return;
    _clearText();
    _scroll = value ? ScrollTextPictures() : null;
  }

  BookShadowCache? _shadows;
  void setPixelRatio(double ratio) {
    if (_shadows?.pixelRatio == ratio) return;
    _shadows?.dispose();
    _shadows = BookShadowCache(ratio);
  }

  BookShadowPainter get paintShadows => _shadows?.paint ?? paintBookShadows;

  final _pictures = <Object, ui.Picture>{};
  Object _key(
    ChapterLayout layout,
    int page,
    ReadingTheme theme,
    ui.Color? backdrop,
  ) => (
    layout.identity,
    ReaderLinkInk.revisionOf(layout.bookId),
    page,
    theme.primary,
    theme.secondary,
    theme.background,
    readingLinkColor(theme),
    // 表格和页眉在这一份文字指令之外绘制，仍使用实际纸面底色。
    ReaderTextPainter.usesBackdropForInk(theme) ? backdrop : null,
  );

  /// 与正式绘制共用同一份指令，只在空闲时提前记录，不生成额外位图。
  void prepare(
    ChapterLayout layout,
    int page,
    ReadingTheme theme,
    void Function(ui.Canvas) draw, {
    ui.Color? backdrop,
  }) {
    final key = _key(layout, page, theme, backdrop);
    if (_scroll case final cache?) {
      cache.prepare(key, draw);
    } else {
      _picture(key, page, draw);
    }
  }

  // 仅预热尚未上屏的段。已缓存的段无需反复栅格化。
  Future<void> warm(
    ChapterLayout layout,
    int page,
    ReadingTheme theme,
    ui.Color? backdrop,
    double ratio,
    void Function() prepare,
  ) async {
    final cache = _scroll;
    if (cache == null) return;
    final key = _key(layout, page, theme, backdrop);
    if (cache.contains(key)) return;
    prepare();
    await cache.warmGlyphs(key, layout.contentSize, ratio);
  }

  ui.Picture _picture(Object key, int page, void Function(ui.Canvas) draw) {
    var picture = _pictures.remove(key);
    if (picture == null) {
      final trace = ReaderWorkTrace.start('page.text_picture', {'page': page});
      final recorder = ui.PictureRecorder();
      draw(ui.Canvas(recorder));
      picture = recorder.endRecording();
      trace?.finish();
    }
    _pictures[key] = picture;
    while (_pictures.length > 3) {
      _pictures.remove(_pictures.keys.first)!.dispose();
    }
    return picture;
  }

  void paint(
    ui.Canvas canvas,
    ChapterLayout layout,
    int page,
    ReadingTheme theme,
    void Function(ui.Canvas) draw, {
    ui.Color? backdrop,
  }) {
    final key = _key(layout, page, theme, backdrop);
    if (_scroll case final cache?) {
      cache.paint(canvas, key, draw);
    } else {
      canvas.drawPicture(_picture(key, page, draw));
    }
  }

  void dispose() {
    _shadows?.dispose();
    _shadows = null;
    _clearText();
  }

  void _clearText() {
    _scroll?.dispose();
    for (final picture in _pictures.values) {
      picture.dispose();
    }
    _pictures.clear();
  }
}
