import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../domain/models/book.dart';
import '../../../../platform/channels/windows_file_associations.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_dialog_action.dart';

Future<void> showFileAssociations(BuildContext context) async {
  final route = ModalRoute.of(context);
  try {
    final initial = await WindowsFileAssociations.read();
    if (!context.mounted || route?.isCurrent == false) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _FileAssociationsDialog(initial),
    );
  } on PlatformException catch (error) {
    if (context.mounted && error.code != 'busy') {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法读取默认打开方式')));
    }
  }
}

class _FileAssociationsDialog extends StatefulWidget {
  const _FileAssociationsDialog(this.initial);
  final WindowsFileAssociations initial;

  @override
  State<_FileAssociationsDialog> createState() =>
      _FileAssociationsDialogState();
}

class _FileAssociationsDialogState extends State<_FileAssociationsDialog> {
  late WindowsFileAssociations _state = widget.initial;
  late final AppLifecycleListener _listener;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(onResume: () => _refresh());
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool? register}) async {
    if (_busy) return;
    _busy = true;
    try {
      // 切回应用时继续展示之前的完整列表，查完七种格式再一次更新。
      final state = await WindowsFileAssociations.read(register: register);
      if (mounted) {
        setState(() {
          _state = state;
          _error = null;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? '无法更新打开方式');
    } finally {
      _busy = false;
    }
  }

  Future<void> _settings() async {
    try {
      await WindowsFileAssociations.openSettings();
    } on PlatformException {
      if (mounted) setState(() => _error = '无法打开 Windows 默认应用设置');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final allowSettings = !_state.portable || _state.registered;
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 410),
      backgroundColor: colors.surface,
      insetPadding: const EdgeInsets.all(18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 18, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '默认打开方式',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final format in BookFormat.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        format.label,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (_state.defaults.contains(format)) ...[
                      Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: colors.actionPrimary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '已默认',
                        style: TextStyle(color: colors.actionPrimary),
                      ),
                    ] else
                      Text('未默认', style: TextStyle(color: colors.textMuted)),
                  ],
                ),
              ),
            if (_error != null)
              Text(_error!, style: TextStyle(color: colors.danger)),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_state.portable)
                  GtDialogAction(
                    label: _state.registered ? '取消注册' : '注册到打开方式',
                    onPressed: () => _refresh(register: !_state.registered),
                    role: _state.registered
                        ? GtDialogActionRole.neutral
                        : GtDialogActionRole.primary,
                    filled: !_state.registered,
                  ),
                if (allowSettings)
                  GtDialogAction(
                    label: '前往系统设置',
                    role: GtDialogActionRole.primary,
                    filled: true,
                    onPressed: _settings,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
