import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../app/di/theme_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../domain/models/custom_reading_theme.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import '../../../core/widgets/reading_delete_confirmation.dart';
import '../../settings/view_models/global_reading_settings.dart';
import '../view_models/reader_settings_view_model.dart';
import 'reader_compact_option.dart';
import 'reader_desktop_layout.dart';
import 'reader_option_autosave.dart';
import 'reader_panel_motion.dart';
import 'reader_theme_editor.dart';
import 'reading_theme_tile.dart';

class ReaderThemeCatalog extends ConsumerStatefulWidget {
  const ReaderThemeCatalog({super.key, required this.bookId});
  final String bookId;
  @override
  ConsumerState<ReaderThemeCatalog> createState() => _ReaderThemeCatalogState();
}

class _ReaderThemeCatalogState extends ConsumerState<ReaderThemeCatalog> {
  final name = TextEditingController();
  List<Color> draft = [];
  bool editing = false;
  bool writing = false;
  CustomReadingTheme? existing;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void edit(
    ReadingTheme current,
    List<CustomReadingTheme> custom, {
    CustomReadingTheme? target,
  }) {
    final saved =
        target ?? custom.where((item) => item.id == current.name).firstOrNull;
    final light = saved != null
        ? ReadingTheme.custom(saved, dark: false)
        : current.isNight
        ? inkPaperTheme
        : current;
    final dark = saved != null
        ? ReadingTheme.custom(saved, dark: true)
        : current.isNight
        ? current
        : charcoalTheme;
    name.text = target?.label ?? '';
    setState(() {
      existing = target;
      draft = [
        light.primary,
        light.background,
        readingLinkColor(light),
        dark.primary,
        dark.background,
        readingLinkColor(dark),
      ];
      editing = true;
    });
  }

  Future<void> save() async {
    if (writing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    ReadingColors colorsAt(int i) {
      int rgb(int index) => draft[index].toARGB32() & 0xffffff;
      return (text: rgb(i), background: rgb(i + 1), link: rgb(i + 2));
    }

    setState(() => writing = true);
    try {
      final theme = CustomReadingTheme(
        id: existing?.id ?? 'custom:${const Uuid().v4()}',
        label: name.text.trim(),
        light: colorsAt(0),
        dark: colorsAt(3),
      );
      await ref
          .read(globalSettingsProvider.notifier)
          .saveTheme(theme, editingExisting: existing != null);
      if (mounted) setState(() => editing = false);
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '保存自定义主题失败');
    } finally {
      if (mounted) setState(() => writing = false);
    }
  }

  Future<void> remove(CustomReadingTheme theme) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final confirmed = await confirmReadingItemDeletion(context, theme.label);
    if (!mounted || confirmed != true || writing) return;
    setState(() => writing = true);
    try {
      await ref.read(globalSettingsProvider.notifier).removeTheme(theme.id);
      if (mounted) setState(() => editing = false);
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '删除自定义主题失败');
    } finally {
      if (mounted) setState(() => writing = false);
    }
  }

  // 面板标题、系统返回、空白处及底部工具栏均经由同一收起入口。
  Future<bool> close() async {
    if (writing) return false;
    if (!editing) return true;
    FocusManager.instance.primaryFocus?.unfocus();
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => GtDialog(
        kind: GtDialogKind.warning,
        title: const Text('主题尚未保存'),
        content: const Text('是否退出自定义主题编辑？'),
        actions: [
          GtDialogAction(
            label: '留下',
            onPressed: () => Navigator.pop(context, false),
          ),
          GtDialogAction(
            label: '退出',
            role: GtDialogActionRole.danger,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (leave == true && mounted) setState(() => editing = false);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final active = ref
        .watch(readerSettingsProvider(widget.bookId))
        .requireValue
        .theme;
    final custom = ref.watch(globalSettingsProvider).requireValue.customThemes;
    final dark = ref.watch(appDarkAppearanceProvider);
    final normalized = name.text.trim().toLowerCase();
    final duplicate =
        ReadingTheme.reservedLabel(normalized) ||
        custom.any(
          (item) =>
              item.id != existing?.id && item.label.toLowerCase() == normalized,
        );
    final reduced = MediaQuery.disableAnimationsOf(context);
    Widget grid(Iterable<ReadingThemeTile> items) => LayoutBuilder(
      builder: (context, box) {
        const gap = 8.0;
        final columns = ((box.maxWidth + gap) / 77).floor().clamp(4, 8);
        // 用每行的 Expanded 分配余数，避免小数像素把最后一项挤到下一行。
        final tiles = items.toList();
        return Column(
          spacing: gap,
          children: [
            for (var start = 0; start < tiles.length; start += columns)
              Row(
                spacing: gap,
                children: [
                  for (var col = 0; col < columns; col++)
                    Expanded(
                      child: start + col < tiles.length
                          ? tiles[start + col]
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
          ],
        );
      },
    );
    ReadingThemeTile tile(ReadingTheme theme, {CustomReadingTheme? saved}) =>
        ReadingThemeTile(
          key: ValueKey('catalog-${theme.name}'),
          theme: theme,
          selected: theme.name == active.name,
          onTap: () => ref
              .read(readerSettingsProvider(widget.bookId).notifier)
              .setTheme(theme),
          onLongPress: saved == null
              ? null
              : () => edit(theme, custom, target: saved),
        );
    final editingSavedTheme = editing && existing != null;
    final panel = ReaderCompactOption(
      key: ValueKey(editing),
      title: Text(editing ? '自定义主题' : '更多阅读主题'),
      actions: [
        if (editingSavedTheme)
          GtDialogAction(
            label: '删除',
            style: GtButton.headerActionStyle,
            role: GtDialogActionRole.danger,
            onPressed: writing ? null : () => remove(existing!),
          ),
        GtDialogAction(
          label: editing ? '保存' : '自定义',
          style: editingSavedTheme ? GtButton.headerActionStyle : null,
          role: GtDialogActionRole.primary,
          onPressed: writing
              ? null
              : editing
              ? (normalized.isEmpty || duplicate ? null : save)
              : () => edit(active, custom),
        ),
        if (editingSavedTheme)
          const SizedBox(width: GtButton.headerActionEndGap),
      ],
      child: editing
          ? ReaderThemeEditor(
              name: name,
              colors: draft,
              duplicate: duplicate,
              onChanged: () => setState(() {}),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  grid(readingThemePresets.map((theme) => tile(theme))),
                  if (custom.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      '我的主题',
                      style: GtText.body(context.gtColors.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    grid(
                      custom.map(
                        (item) => tile(
                          ReadingTheme.custom(item, dark: dark),
                          saved: item,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
    return ReaderOptionAutosave(
      save: close,
      child: AnimatedSwitcher(
        duration: reduced ? Duration.zero : readerPanelEnterDuration,
        reverseDuration: reduced ? Duration.zero : readerPanelExitDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: readerPanelTransition,
        layoutBuilder: (child, old) => Stack(
          alignment: readerUsesDesktopPanels
              ? Alignment.topRight
              : Alignment.bottomCenter,
          children: [
            for (final item in old) IgnorePointer(child: item),
            ?child,
          ],
        ),
        child: panel,
      ),
    );
  }
}
