import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/reading_color_swatch.dart';
import 'reader_theme_picker.dart';

class ReaderThemeEditor extends StatefulWidget {
  const ReaderThemeEditor({
    super.key,
    required this.name,
    required this.colors,
    required this.duplicate,
    required this.onChanged,
  });
  final TextEditingController name;
  final List<Color> colors;
  final bool duplicate;
  final VoidCallback onChanged;
  @override
  State<ReaderThemeEditor> createState() => _ReaderThemeEditorState();
}

class _ReaderThemeEditorState extends State<ReaderThemeEditor> {
  // 每组三个色值的顺序与设置行、预览和保存记录一致。
  static const rows = ['文字颜色', '背景颜色', '链接颜色'];
  TextEditingController get name => widget.name;
  List<Color> get draft => widget.colors;
  bool get duplicate => widget.duplicate;
  Color get ink => context.gtColors.textPrimary;
  Color get line => context.gtColors.borderSubtle;
  Color get action => context.gtColors.actionPrimary;
  Color get red => context.gtColors.danger;
  Future<void> pick(int i) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final old = draft[i];
    final done = await showDialog<bool>(
      context: context,
      builder: (c) => Dialog(
        insetPadding: const EdgeInsets.all(20),
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 348),
          child: ReadingColorPicker(
            initial: old,
            title: '${i < 3 ? '浅色' : '深色'} · ${rows[i % 3]}',
            surface: context.gtColors.surface,
            ink: ink,
            onChanged: (color) {
              if (mounted) setState(() => draft[i] = color);
            },
            onCancel: () => Navigator.pop(c, false),
            onDone: () => Navigator.pop(c, true),
          ),
        ),
      ),
    );
    if (done != true && mounted) setState(() => draft[i] = old);
  }

  Widget sample(int i) => Container(
    key: ValueKey('theme-sample-$i'),
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: draft[i + 1],
      borderRadius: BorderRadius.circular(GtRadius.control),
      border: Border.all(color: draft[i].withValues(alpha: .19)),
    ),
    child: Text.rich(
      TextSpan(
        children: [
          const TextSpan(text: '一切众生，本来而有，圆满清净，同于涅槃。\n'),
          TextSpan(
            text: '网盘下载链接',
            style: TextStyle(
              color: draft[i + 2],
              decoration: TextDecoration.underline,
              decorationColor: draft[i + 2],
            ),
          ),
        ],
      ),
      style: GtText.body(draft[i]).copyWith(fontSize: 16, height: 1.5),
    ),
  );
  Widget scheme(int start) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(start == 0 ? '浅色主题' : '深色主题', style: GtText.sectionTitle(ink)),
      const SizedBox(height: 4),
      for (var i = 0; i < 3; i++)
        SizedBox(
          height: 38,
          child: Row(
            children: [
              Expanded(child: Text(rows[i], style: GtText.body(ink))),
              SizedBox(
                width: 80,
                height: 28,
                child: Semantics(
                  label: '${start == 0 ? '浅色' : '深色'}${rows[i]}',
                  child: GtButton.raw(
                    key: ValueKey('color-${start + i}'),
                    borderRadius: BorderRadius.circular(GtRadius.control),
                    onPressed: () => pick(start + i),
                    child: ReadingColorSwatch(
                      height: 28,
                      background: draft[start + i],
                      child: Center(
                        child: Text(
                          hexOf(draft[start + i]).toUpperCase(),
                          style: GtText.caption(
                            draft[start + i].computeLuminance() > .18
                                ? Colors.black87
                                : Colors.white,
                          ).copyWith(fontSize: 11),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      const SizedBox(height: 5),
      sample(start),
    ],
  );
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('主题名称', style: GtText.body(ink)),
        const SizedBox(height: 5),
        SizedBox(
          height: 40,
          child: TextField(
            controller: name,
            key: const Key('theme-name'),
            onChanged: (_) => widget.onChanged(),
            style: GtText.body(ink),
            decoration: InputDecoration(
              hintText: '输入主题名称',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(GtRadius.control),
                borderSide: BorderSide(color: duplicate ? red : line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(GtRadius.control),
                borderSide: BorderSide(color: duplicate ? red : action),
              ),
            ),
          ),
        ),
        if (duplicate) Text('主题名称已存在', style: GtText.caption(red)),
        const SizedBox(height: 12),
        scheme(0),
        const SizedBox(height: 12),
        Divider(height: 1, color: line),
        const SizedBox(height: 12),
        scheme(3),
      ],
    ),
  );
}
