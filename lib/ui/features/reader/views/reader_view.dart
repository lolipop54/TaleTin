import '../widgets/reader_link_ink.dart';
import '../widgets/vertical_table_viewer.dart';

import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:taletin/ui/core/widgets/gt_dialog_action.dart';

import 'dart:async';

import '../../../../core/diagnostics/reader_turn_state_diagnostics.dart';
import '../../../../core/diagnostics/reader_work_trace.dart';
import '../../../../core/diagnostics/book_opening_diagnostics.dart';

import '../widgets/completion_prompt.dart';
import '../widgets/reader_performance.dart';
import '../widgets/turn_trace.dart' show traceTurn;
import '../widgets/reader_turn_state_boundary.dart';
import '../widgets/reader_source_changed_page.dart';
import '../widgets/source_book_opening.dart';
import '../view_models/reader_source_change.dart';

import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/physics.dart' show FrictionSimulation;
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;

import '../../../../domain/models/locator.dart';

import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/widgets/book_loading.dart';
import '../../../core/widgets/frame_fade.dart';
import '../../../core/widgets/touch_frame_sampling.dart';
import '../../../../app/router/reader_route_page.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../app/di/remote_picture_providers.dart';
import '../../../../app/di/theme_providers.dart';
import '../../settings/view_models/global_reading_settings.dart';
import '../../../../app/di/completion_providers.dart';
import '../../../../app/di/reading_controls_providers.dart';
import '../../../../platform/channels/reading_window.dart';
import '../widgets/reader_leave.dart';
import '../widgets/reader_swipe_exit.dart';
import '../../../../app/di/statistics_providers.dart';
import '../widgets/reading_statistics_scope.dart';
import '../../../../domain/models/annotation.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/models/reading_settings.dart';
import '../../../../domain/models/picture_reading.dart';
import '../widgets/picture_raster.dart';
import '../widgets/picture_crop.dart';
import '../widgets/reader_image_gallery.dart' show PictureGalleryOpener;
import '../widgets/picture_zoom.dart';
import '../../../../domain/repositories/reading_controls_repository.dart';
import '../../../../domain/services/screen_controls.dart';
import '../../../../domain/services/toc_entry_index.dart';
import '../../../../engine/layout/chapter_layout.dart';
import '../../../../core/diagnostics/reader_delivery_experiments.dart';
import '../../../../engine/selection/selection_range.dart';
import '../../../../engine/selection/selection_rects.dart';
import '../../../../engine/layout/layout_options.dart';
import '../../../../engine/layout/layout_work_gate.dart';
import '../../../../platform/reading_font_binding.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../view_models/original_layout_controller.dart';
import '../view_models/reader_session_view_model.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/note_editor_controller.dart';
import '../view_models/reader_view_model.dart';
import '../view_models/reading_shortcuts.dart';
import '../view_models/automatic_reading.dart';
import '../widgets/original_reader_area.dart';
import '../widgets/pdf_reader_area.dart';
import '../view_models/pdf_book_provider.dart';
import '../view_models/pdf_viewport.dart';
import '../widgets/original_host_controller.dart';
import '../widgets/page_canvas.dart';
import '../widgets/footnote_popover.dart';
import '../widgets/book_paper.dart';
import '../../../../engine/layout/vertical/vertical_paper.dart';
import '../widgets/book_raster_size.dart' show paperImageAspect;
import '../../../../engine/layout/book_background.dart';
import '../view_models/visible_spread.dart';
import '../../../../engine/layout/vertical/writing_direction.dart';
import '../widgets/simplified_scroll_area.dart';
import '../widgets/paper_scroll_drag.dart';
import '../widgets/picture_scroll_area.dart';
import '../widgets/original_scroll_area.dart';
import '../widgets/reader_display_transition.dart';
import '../widgets/reader_content_viewport.dart';
import '../widgets/book_page_footer.dart';
import '../widgets/reader_desktop_layout.dart';
import '../widgets/desktop_contents_workspace.dart';
import '../widgets/reader_desktop_region.dart';
import '../widgets/reader_link_cursor.dart';
import '../widgets/reader_paged_image.dart';
import '../widgets/reader_information.dart';
import '../widgets/fold_frames.dart';
import '../widgets/page_curl_texture.dart';
import '../widgets/ink_wash_reveal.dart';
import '../widgets/page_information.dart';
import '../widgets/page_raster_cache.dart';
import '../widgets/prepared_page.dart';
import '../widgets/remote_picture_page.dart';
import '../widgets/reader_paper_bars.dart';
import '../../../core/theme/paper_bar_colors.dart';
import '../widgets/prepared_page_cache.dart';
import '../../../../domain/repositories/chapter_content_repository.dart';
import '../widgets/automatic_scan_area.dart';
import '../widgets/scan_frames.dart';
import '../widgets/page_turn_area.dart';
import '../widgets/panel_auto.dart';
import '../widgets/book_search_page_host.dart';
import '../view_models/book_search_controller.dart';
import '../view_models/book_search_navigation.dart';
import '../view_models/reader_progress_return.dart';
import '../view_models/reader_highlights.dart';
import '../widgets/search_return_bar.dart';
import '../widgets/panel_brightness.dart';
import '../../settings/widgets/settings_slider.dart';
import '../../settings/view_models/settings_view_model.dart'
    show statusInfoVisibleProvider;
import '../widgets/panel_contents.dart';
import '../widgets/panel_tts.dart';
import '../widgets/panel_typography.dart';
import '../widgets/reader_sheet.dart';
import '../widgets/reader_control_theme.dart';
import '../widgets/reader_panel_motion.dart';
import '../widgets/reader_bookmark.dart';
import '../widgets/reader_toolbar.dart';
import '../widgets/selection_actions.dart';
import '../widgets/thought_marker.dart';
import '../widgets/thought_popover.dart';
import '../widgets/selection_handles.dart';
import '../widgets/listening_follow.dart';
import '../view_models/listening_view_state.dart';
import '../view_models/listening_panel_view_model.dart';
import '../../../../engine/selection/speech_rects.dart';
import '../../../core/widgets/gt_icon.dart';

part '../widgets/reader_content.dart';
part '../widgets/reader_reading_content.dart';
part '../widgets/reader_page_area.dart';
part '../widgets/reader_page_content.dart';
part '../widgets/reader_spread_area.dart';
part '../widgets/picture_spread.dart';
part '../widgets/vertical_scroll.dart';
part '../widgets/reader_spread_preparation.dart';
part '../widgets/spread_page_content.dart';
part '../widgets/reader_page_preparation.dart';
part '../widgets/reader_page_selection.dart';
part '../widgets/reader_top_bar.dart';
part '../widgets/reader_bottom_controls.dart';
part '../widgets/reader_notice.dart';
part '../widgets/note_editor_panel.dart';

/// 阅读页（参考图 02/03）。
/// 三层结构：正文层（真实排版）→ 控制层 → 子面板层。
/// 点击正文中间区域切换控制层；返回键依次关闭面板/控制层再退出。
class ReaderView extends ConsumerWidget {
  const ReaderView({super.key, required this.bookId});

  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SourceBookOpening(
    bookId: bookId,
    child: _ReaderScope(
      bookId: bookId,
      child: ListeningFollow(
        bookId: bookId,
        child: ReaderControlTheme(
          bookId: bookId,
          child: _ReaderBody(bookId: bookId),
        ),
      ),
    ),
  );
}

/// 阅读页的外围处理：窗口亮度与阅读位置。
///
/// - 亮度：全局阅读亮度作用到窗口，离开阅读页恢复原亮度（设计文档 2.3）；
/// - 位置：应用切到后台时记一次当前位置（设计文档 7.1）。翻页、换章时已经
///   各写一次，这里补的是「读到一半直接切后台或被系统回收」；因此不依赖
///   dispose 提交数据（设计文档 4.2）。
class _ReaderScope extends ConsumerStatefulWidget {
  const _ReaderScope({required this.bookId, required this.child});

  final String bookId;
  final Widget child;

  @override
  ConsumerState<_ReaderScope> createState() => _ReaderScopeState();
}

class _ReaderScopeState extends ConsumerState<_ReaderScope>
    with WidgetsBindingObserver {
  late final ReadingWindow _window;
  final _orientationOwner = Object();
  MediaQueryData? _readingMetrics;
  bool? _landscape;
  void _orient(bool value) {
    if (_landscape == value || _window.exiting.value) return;
    _landscape = value;
    unawaited(_window.setReaderLandscape(_orientationOwner, value));
  }

  late final AppLifecycleListener _lifecycle;
  final _sampling = TouchFrameSampling();

  /// dispose 里不能再读 Provider，先把屏幕能力拿在手上
  late final ScreenControls _screen = ref.read(screenControlsProvider);
  late final AutomaticReadingNotifier _automatic;

  void _persist() {
    unawaited(
      _automatic.pause(save: false).then((_) async {
        if (!mounted) return;
        await ref
            .read(readerSessionProvider(widget.bookId).notifier)
            .flushPendingPosition();
      }),
    );
  }

  @override
  void dispose() {
    ReaderLinkInk.closeBook(widget.bookId);
    WidgetsBinding.instance.removeObserver(this);
    _sampling.release();
    _lifecycle.dispose();
    unawaited(_window.leaveReading(_orientationOwner));
    unawaited(_automatic.pause(save: false));
    // 离开阅读页：窗口恢复系统亮度
    unawaited(_screen.setWindowBrightness(null));
    super.dispose();
  }

  /// 旋转、分屏或键盘弹出都会改变窗口占位；控制层按最新分类占位重新留白。
  @override
  void didChangeMetrics() {
    if (readerTurnStateDiagnosticsEnabled && Platform.isWindows) {
      final view = View.of(context);
      final details = {
        'width': view.physicalSize.width,
        'height': view.physicalSize.height,
        'pixelRatio': view.devicePixelRatio,
      };
      ReaderTurnStateDiagnostics.record('window.metrics', details);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ReaderTurnStateDiagnostics.record('window.frame', details);
      });
    }
    unawaited(_window.refreshBarInsets());
  }

  @override
  void initState() {
    super.initState();
    _window = ref.read(readingWindowProvider)..enterReading(_orientationOwner);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_window.refreshBarInsets());
    _sampling.acquire(
      enabled: !const bool.fromEnvironment('GT_DISABLE_READER_RESAMPLING'),
    );
    // 即使从未操作自动阅读，也要在界面有效时取得退出所需的引用。
    _automatic = ref.read(automaticReadingProvider(widget.bookId).notifier);
    // 创建时就注册后台监听；延迟到退出时创建会漏掉整次阅读期间的后台事件。
    _automatic.setForeground(
      WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final foreground = state == AppLifecycleState.resumed;
        _automatic.setForeground(foreground);
        // 回前台时系统可能重新应用了系统栏，占位以窗口实际值为准。
        if (foreground) unawaited(_window.refreshBarInsets());
        if (!foreground) _persist();
      },
    );
    // 进页面先按当前已知的设置设一次亮度：设置还在读时是 null（跟随系统），
    // 读出来之后由下面的 listen 生效
    unawaited(
      _screen.setWindowBrightness(
        ref.read(readerSettingsProvider(widget.bookId)).value?.brightness,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(automaticReadingProvider(widget.bookId));
    final orientation = ref
        .watch(readerSettingsProvider(widget.bookId))
        .value
        ?.fontSettings
        .landscape;
    if (orientation != null) _orient(orientation);
    ref.listen(readerProvider, (_, next) {
      if (next.panel != ReaderPanel.brightness &&
          ref.read(brightnessPreviewProvider(widget.bookId)) != null) {
        ref.read(brightnessPreviewProvider(widget.bookId).notifier).set(null);
      }
      if (next.controlsVisible ||
          next.panel != ReaderPanel.none ||
          next.selection != null ||
          next.note != null) {
        unawaited(
          next.selection != null || next.note != null
              ? _automatic.discard()
              : _automatic.pause(),
        );
      }
    });
    ref.listen(readerSettingsProvider(widget.bookId), (previous, next) {
      final old = previous?.value, current = next.value;
      if (old == null || current == null) return;
      final normalized = old.settings.copyWith(
        autoScrollSpeed: current.settings.autoScrollSpeed,
        autoScanSeconds: current.settings.autoScanSeconds,
        autoKeepAwake: current.settings.autoKeepAwake,
      );
      if (normalized == current.settings && old.theme == current.theme) {
        _automatic.updateSettings(current.settings);
      } else {
        unawaited(_automatic.discard());
      }
    });
    // 全局阅读亮度变化立刻作用到当前窗口
    ref.listen(
      readerSettingsProvider(widget.bookId).select((s) => s.value?.brightness),
      (_, brightness) => unawaited(
        _screen.setWindowBrightness(
          ref.read(brightnessPreviewProvider(widget.bookId)) ?? brightness,
        ),
      ),
    );
    ref.listen(brightnessPreviewProvider(widget.bookId), (_, preview) {
      unawaited(
        _screen.setWindowBrightness(
          preview ??
              ref.read(readerSettingsProvider(widget.bookId)).value?.brightness,
        ),
      );
    });
    // 一次交接排版与滚动方式，避免恢复全局时两个回调互相覆盖位置。
    ref.listen(
      readerSettingsProvider(widget.bookId).select(
        (s) => s.value == null
            ? null
            : (
                s.value!.settings.layoutMode,
                s.value!.settings.pageTurnEffect == PageTurnEffect.scroll,
                s.value!.settings.writingMode,
              ),
      ),
      (previous, next) {
        if (next == null || previous == next) return;
        if (ref.read(readerSourceChangeProvider(widget.bookId))) return;
        final session = ref.read(readerSessionProvider(widget.bookId)).value;
        final updated = ref
            .read(readerSettingsProvider(widget.bookId))
            .value
            ?.settings;
        final vertical =
            updated != null &&
            readsRightToLeft(session?.book.format, session?.content, updated);
        unawaited(
          ref
              .read(readerSessionProvider(widget.bookId).notifier)
              .switchReadingDisplay(next.$1, next.$2 && !vertical)
              .catchError((Object error, StackTrace stack) {
                if (!mounted) return;
                if (isSourceChange(error)) {
                  ref
                      .read(readerSourceChangeProvider(widget.bookId).notifier)
                      .markChanged();
                } else {
                  Error.throwWithStackTrace(error, stack);
                }
              }),
        );
      },
    );
    return ValueListenableBuilder<bool>(
      valueListenable: _window.exiting,
      builder: (context, leaving, child) {
        // 恢复系统栏期间保留旧阅读画布，书架在下面按新安全区完成布局。
        if (!leaving || _readingMetrics == null) {
          _readingMetrics = MediaQuery.of(context);
        }
        return MediaQuery(
          data: _readingMetrics!,
          child: AbsorbPointer(absorbing: leaving, child: child),
        );
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        // 离开阅读页时自动阅读的 Provider 可能已经释放，迟到的指针事件直接忽略
        onPointerDown: (_) {
          try {
            _automatic.pointerDown();
          } on Object {
            // Provider 已随页面释放；这一下点击不必再记录
          }
        },
        child: widget.child,
      ),
    );
  }
}

/// 控制层留白：每个开关只管自己那一侧的系统栏。
/// 显示顶部状态栏时，状态栏所在的边（以及横屏时同一侧的挖孔）留白；
/// 隐藏后那一边归零，内容直接贴到屏幕边缘。底部导航栏同理。
/// [native] 是原生的分类占位（物理像素），为空时退回整块安全区。
EdgeInsets readerControlInsets(
  BuildContext context,
  ReadingBarInsets? native, {
  required bool statusBar,
  required bool navigationBar,
}) {
  final media = MediaQuery.of(context);
  if (native != null) {
    final ratio = media.devicePixelRatio;
    final inset = native.controls(
      statusBar: statusBar,
      navigationBar: navigationBar,
    );
    return EdgeInsets.fromLTRB(
      inset.left / ratio,
      inset.top / ratio,
      inset.right / ratio,
      inset.bottom / ratio,
    );
  }
  return EdgeInsets.only(
    left: statusBar ? media.padding.left : 0,
    top: statusBar ? media.padding.top : 0,
    right: navigationBar ? media.padding.right : 0,
    bottom: navigationBar ? media.viewPadding.bottom : 0,
  );
}
