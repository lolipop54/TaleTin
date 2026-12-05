import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';
import 'gt_dialog_action.dart';

/// 长按删除自定义阅读背景和主题时，使用同一个确认弹窗。
Future<bool?> confirmReadingItemDeletion(BuildContext context, String label) =>
    showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: context.gtColors.surface,
        title: Text('删除$label？'),
        actions: [
          GtDialogAction(
            label: '取消',
            onPressed: () => Navigator.pop(context, false),
          ),
          GtDialogAction(
            label: '删除',
            role: GtDialogActionRole.danger,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
