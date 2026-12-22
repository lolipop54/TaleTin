import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:taletin/ui/core/widgets/gt_switch.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/reading_controls_providers.dart';
import '../../../../domain/models/book.dart';
import '../../../../domain/models/reading_settings.dart';
import '../../../../domain/repositories/reading_controls_repository.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/reader_view_model.dart';
import 'reader_compact_option.dart';
import 'reader_desktop_layout.dart';
import 'reader_option_autosave.dart';
import 'reader_option_route.dart';
import 'reader_panel_motion.dart';
import 'reader_turn_choices.dart';
import '../../settings/views/reading_shortcuts_view.dart';
import '../../settings/widgets/reading_choice_select.dart';
import '../../settings/widgets/reading_controls_options.dart';
import '../../settings/widgets/settings_action.dart';
import '../../settings/widgets/settings_row.dart';

Future<void> showReaderLayoutOption(
  BuildContext context,
  WidgetRef ref,
  String bookId, {
  required bool turn,
}) async {
  final container = ProviderScope.containerOf(context);
  final lease = container.listen(readerSettingsProvider(bookId), (_, _) {});
  try {
    final settings = await container.read(
      readerSettingsProvider(bookId).future,
    );
    if (!context.mounted) return;
    // 卡片图片解码完成后才换层，不在新面板打开后逐张补图。
    if (turn) {
      final fixedView = (await container.read(readingControlsProvider.future))
          .pdfFixedViewMode;
      if (!context.mounted) return;
      await ReaderTurnChoices.prepare(
        context,
        effects: settings.pageTurnChoices(fixedView: fixedView),
      );
    } else {
      await container.read(readingControlsReadyProvider.future);
    }
    if (!context.mounted) return;
    await showReaderOption<void>(
      context,
      ref,
      (_) => ReaderLayoutOption(
        bookId: bookId,
        pdfMode: settings.pdfMode,
        turn: turn,
      ),
      bookId: bookId,
      shrinkWrap: true,
      useDefaultSurface: turn || !readerUsesDesktopPanels,
    );
  } catch (appError, appStack) {
    AppErrors.report(appError, appStack, operation: '打开排版选项失败');
    container.read(readerProvider.notifier).showNotice('设置选项未能打开，请重试');
  } finally {
    lease.close();
  }
}

/// 翻页收起时保存；首行缩进点击后就保存并应用，不必等待面板收起。
class ReaderLayoutOption extends ConsumerStatefulWidget {
  const ReaderLayoutOption({
    super.key,
    required this.bookId,
    required this.pdfMode,
    required this.turn,
  });
  final String bookId;
  final bool pdfMode;
  final bool turn;
  @override
  ConsumerState<ReaderLayoutOption> createState() => _LayoutOptionState();
}

class _LayoutOptionState extends ConsumerState<ReaderLayoutOption> {
  PageTurnEffect? _effect;
  bool _saving = false;
  bool _showShortcuts = false;
  Future<bool>? _pending;

  PageTurnEffect _effective(PageTurnEffect effect, bool freePdf) =>
      freePdf ? effect.forPdfFreeView() : effect;

  bool _backFromShortcuts() {
    if (!_showShortcuts) return false;
    _showShortcutLevel(false);
    return true;
  }

  void _showShortcutLevel(bool show) {
    if (_showShortcuts == show) return;
    if (!MediaQuery.disableAnimationsOf(context)) {
      ref
          .read(readerControlsMotionProvider.notifier)
          .begin(readerPanelEnterDuration);
    }
    setState(() => _showShortcuts = show);
  }

  Future<bool> _save() async {
    if (!widget.turn) return await _pending ?? true;
    final effect = _effect;
    if (effect == null) return true;
    final current = ref
        .read(readerSettingsProvider(widget.bookId))
        .requireValue;
    if (current.pdfMode != widget.pdfMode || current.originalSpreadCurlOnly) {
      return true;
    }
    final freePdf = current.freePdfView(
      fixedView: ref.read(pdfFixedViewModeProvider),
    );
    final chosen = _effective(effect, freePdf);
    if (chosen == current.settings.pageTurnEffect) return true;
    setState(() => _saving = true);
    try {
      final vm = ref.read(readerSettingsProvider(widget.bookId).notifier);
      vm.setPageTurnEffect(chosen);
      await vm.pendingWrites;
      final saved = ref
          .read(readerSettingsProvider(widget.bookId))
          .value!
          .settings;
      return saved.pageTurnEffect == chosen;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final panel = _showShortcuts
        ? ReadingShortcutsView(
            onBack: _backFromShortcuts,
            readerFrame: (title, reset, rows) => ReaderCompactOption(
              title: title,
              actions: [reset],
              child: rows,
            ),
          )
        : ReaderCompactOption(
            key: const PageStorageKey('reader-layout-option'),
            title: Text(widget.turn ? '翻页方式' : '更多设置'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: widget.turn ? _turnOptions() : _otherOptions(),
            ),
          );
    return ReaderOptionAutosave(
      save: _save,
      onBack: _backFromShortcuts,
      child: readerUsesDesktopPanels && !widget.turn
          ? _desktopLevels(context, panel)
          : panel,
    );
  }

  Widget _desktopLevels(BuildContext context, Widget panel) {
    // 两层各自带背景和边框，滑入时一起移动，工具栏仍由原来的路由保持原位。
    final surface = ReaderPanelSurface(
      key: ValueKey(_showShortcuts),
      child: panel,
    );
    if (MediaQuery.disableAnimationsOf(context)) return surface;
    return AnimatedSwitcher(
      duration: readerPanelEnterDuration,
      reverseDuration: readerPanelExitDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: readerPanelTransition,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topRight,
        children: [
          for (final transition in [...previous, ?current])
            IgnorePointer(
              key: transition.key,
              ignoring: transition != current,
              child: ExcludeFocus(
                excluding: transition != current,
                child: transition,
              ),
            ),
        ],
      ),
      child: surface,
    );
  }

  Widget _turnOptions() {
    final current = ref
        .watch(readerSettingsProvider(widget.bookId))
        .requireValue;
    final fixedView = ref.watch(pdfFixedViewModeProvider);
    final freePdf = current.freePdfView(fixedView: fixedView);
    final effect = _effect;
    return ReaderTurnChoices(
      selected: effect == null
          ? current.pageTurnFor(fixedView: fixedView)
          : _effective(effect, freePdf),
      curlOnly: current.originalSpreadCurlOnly,
      effects: current.pageTurnChoices(fixedView: fixedView),
      onSelect: (effect) {
        if (!_saving) setState(() => _effect = effect);
      },
    );
  }

  Widget _otherOptions() {
    final current = ref
        .watch(readerSettingsProvider(widget.bookId))
        .requireValue;
    final saved = current.fontSettings;
    final pageTurn = current.pdfMode
        ? saved.pdfPageTurnEffect
        : saved.pageTurnEffect;
    final vm = ref.read(readerSettingsProvider(widget.bookId).notifier);
    final canRotate = defaultTargetPlatform != TargetPlatform.windows;
    Widget option(
      String label,
      String key,
      bool value,
      ValueChanged<bool> set,
    ) => Padding(
      padding: EdgeInsets.zero,
      child: _toggle(label, key, value, (next) {
        set(next);
        _pending = vm.pendingWrites.then((_) => true);
      }),
    );
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!current.pdfMode && current.pictures == null)
            option('首行缩进', 'reader-indent-switch', saved.indent, vm.setIndent),
          if (!current.layoutMode.isOriginal &&
              (current.format?.usesOriginalWebView == true ||
                  current.format == BookFormat.txt))
            SettingsRow(
              divider: false,
              label: '文字方向',
              trailing: ReadingChoiceSelect<ReaderWritingMode>(
                key: const Key('reader-writing-direction'),
                value: saved.writingMode,
                options: ReaderWritingMode.values,
                label: (mode) => mode.label,
                onChanged: (mode) {
                  vm.setWritingMode(mode);
                  _pending = vm.pendingWrites.then((_) => true);
                },
              ),
            ),
          if (!current.layoutMode.isOriginal)
            SettingsRow(
              divider: false,
              label: '图片查看',
              trailing: ReadingChoiceSelect(
                key: const Key('reader-image-viewing-select'),
                value: ref.watch(
                  current.pictures == null
                      ? imageViewingGestureProvider
                      : archiveImageViewingGestureProvider,
                ),
                options: ImageViewingGesture.values,
                label: (gesture) => switch (gesture) {
                  ImageViewingGesture.tap => '轻点',
                  ImageViewingGesture.longPress => '长按',
                },
                onChanged: (value) => saveSetting(
                  context,
                  () => ref
                      .read(readingControlsProvider.notifier)
                      .change(
                        imageViewingGesture: current.pictures == null ? value : null,
                        archiveImageViewingGesture: current.pictures != null ? value : null,
                      ),
                ),
              ),
            ),
          if (!current.pdfMode && current.pictures == null)
            option(
              '书边效果',
              'reader-book-edges-switch',
              saved.bookEdges,
              vm.setBookEdges,
            ),
          if (canRotate)
            option(
              '横屏',
              'reader-landscape-switch',
              saved.landscape,
              vm.setLandscape,
            ),
          if (canRotate && !current.pdfMode && current.pictures == null)
            option(
              '横屏双列排版',
              'reader-landscape-spread-switch',
              saved.landscapeSpread,
              vm.setLandscapeSpread,
            ),
          ReadingControlsOptions(
            includeKeepAwake: false,
            includeEdgeContents: !current.layoutMode.isOriginal,
            includePdfFixedViewMode: current.pdfMode,
            includeTurnDuration:
                !current.layoutMode.isOriginal || current.pdfMode,
            includeLeftTapNextPage:
                (!current.layoutMode.isOriginal || current.pdfMode) &&
                pageTurn != PageTurnEffect.scroll,
            onOpenShortcuts: !current.layoutMode.isOriginal || current.pdfMode
                ? () => _showShortcutLevel(true)
                : null,
          ),
        ],
      ),
    );
  }

  Widget _toggle(
    String label,
    String key,
    bool value,
    ValueChanged<bool> onChange,
  ) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GtText.body(context.gtColors.textPrimary)
                .copyWith(fontSize: 14),
          ),
        ),
        GtSwitch(
          key: Key(key),
          value: value,
          onChanged: _saving ? null : onChange,
        ),
      ],
    ),
  );
}
