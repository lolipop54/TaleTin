import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_icon.dart';
import '../../../core/widgets/gt_round_action_button.dart';
import '../../cloud/cloud_view.dart';
import '../../import/widgets/folder_import.dart';

/// 先收起下拉菜单再调起系统文件选择器或底部面板。
class ShelfImportMenu extends ConsumerStatefulWidget {
  const ShelfImportMenu({super.key, required this.onLocal});
  final VoidCallback onLocal;
  @override
  ConsumerState<ShelfImportMenu> createState() => _ShelfImportMenuState();
}

class _ShelfImportMenuState extends ConsumerState<ShelfImportMenu> {
  bool active = false;
  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    return FPopoverMenu(
      control: FPopoverControl.managed(
        onChange: (open) {
          if (mounted) setState(() => active = open);
        },
      ),
      overlayLocation: OverlayChildLocation.rootOverlay,
      cutout: false,
      hideRegion: FPopoverHideRegion.anywhere,
      style: FPopoverMenuStyleDelta.delta(
        barrierFilter: () =>
            (_, _) =>
                const ColorFilter.mode(Colors.transparent, BlendMode.srcOver),
      ),
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      menuBuilder: (_, controller, _) => [
        FItemGroup(
          children: [
            for (final (id, label, icon) in [
              ('local', '本地导入', Icons.folder_open_outlined),
              if (defaultTargetPlatform == TargetPlatform.windows)
                ('folders', '按文件夹导入', Icons.folder_copy_outlined),
              ('online', '在线连接', Icons.cloud_outlined),
            ])
              FItem(
                key: ValueKey('import-$id'),
                prefix: Icon(icon, size: 19, color: colors.textPrimary),
                title: Text(
                  label,
                  style: TextStyle(fontSize: 15, color: colors.textPrimary),
                ),
                onPress: () async {
                  await controller.hide();
                  if (!context.mounted) return;
                  if (id == 'local') {
                    widget.onLocal();
                  } else if (id == 'folders') {
                    await showFolderImport(context, ref);
                  } else {
                    await showCloudSheet(context, ref);
                  }
                },
              ),
          ],
        ),
      ],
      builder: (context, controller, _) {
        void toggle() {
          setState(() => active = true);
          controller.toggle();
        }

        return PopScope(
          canPop: !active,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && active) controller.hide();
          },
          child: GtRoundActionButton(
            key: const ValueKey('shelf-import'),
            tooltip: '导入书籍',
            icon: GtIcons.folderPlus,
            onPressed: toggle,
          ),
        );
      },
    );
  }
}
