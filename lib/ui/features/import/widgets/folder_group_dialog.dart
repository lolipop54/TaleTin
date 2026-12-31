import 'package:flutter/material.dart';

import '../../../core/widgets/gt_dialog_action.dart';
import '../../../core/widgets/gt_group_tabs.dart';

class FolderGroupDialog extends StatefulWidget {
  const FolderGroupDialog({
    super.key,
    required this.initial,
    required this.groups,
    required this.validate,
  });
  final String? initial;
  final Set<String> groups;
  final String? Function(String) validate;
  @override
  State<FolderGroupDialog> createState() => _FolderGroupDialogState();
}

class _FolderGroupDialogState extends State<FolderGroupDialog> {
  late final _input = TextEditingController(text: widget.initial);
  final _active = GlobalKey();
  String? _error;
  String? get _selected {
    final value = _input.text.trim();
    return value.isEmpty || widget.groups.contains(value) ? value : null;
  }

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _active.currentContext;
      if (!mounted || ctx == null) return;
      // 只移动标签栏，不带动外层弹窗或键盘上方的表单。
      final position = Scrollable.of(ctx).position;
      if (position.maxScrollExtent > 0) {
        position.ensureVisible(ctx.findRenderObject()!, alignment: .5);
      }
    });
  }

  void _choose(String name) {
    setState(() {
      _input.value = TextEditingValue(
        text: name,
        selection: TextSelection.collapsed(offset: name.length),
      );
      _error = null;
    });
    _reveal();
  }

  void _confirm() {
    final name = _input.text.trim();
    // 空串代表明确选择未分组，关闭或取消则返回 null。
    final problem = name.isEmpty ? null : widget.validate(name);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.pop(context, name);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chips = GtGroupTabs(context);
    final selected = _selected;
    return GtDialog(
      kind: GtDialogKind.edit,
      title: const Text('导入到分组'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _input,
            maxLength: 40,
            decoration: InputDecoration(errorText: _error),
            onChanged: (_) {
              if (_selected == selected && _error == null) return;
              setState(() => _error = null);
              if (_selected != null) _reveal();
            },
          ),
          const SizedBox(height: 8),
          chips.scroll(
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: chips.spacing,
              children: [
                for (final name in ['', ...widget.groups])
                  KeyedSubtree(
                    key: name == selected ? _active : null,
                    child: chips.tab(
                      ValueKey('folder-group:$name'),
                      name.isEmpty ? '未分组' : name,
                      name == selected,
                      false,
                      () => _choose(name),
                    ),
                  ),
              ],
            ),
            key: const ValueKey('folder-group-scroll'),
          ),
        ],
      ),
      actions: [
        GtDialogAction(label: '取消', onPressed: () => Navigator.pop(context)),
        GtDialogAction(
          label: '确定',
          role: GtDialogActionRole.primary,
          onPressed: _confirm,
        ),
      ],
    );
  }
}
