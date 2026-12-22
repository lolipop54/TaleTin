import 'package:flutter/material.dart';
import 'package:taletin/ui/core/theme/app_theme.dart';
import 'package:taletin/ui/core/theme/gt_tokens.dart';
import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:taletin/ui/core/widgets/gt_icon.dart';
import 'package:taletin/ui/core/widgets/main_page_heading.dart';

import '../view_models/update_view_model.dart';

class UpdateHeader extends StatelessWidget {
  const UpdateHeader({
    super.key,
    required this.model,
    required this.check,
    required this.install,
    required this.compact,
  });
  final UpdateViewModel model;
  final VoidCallback check, install;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final state = model.phase;
    final latest = model.update?.release.version;
    final isNew =
        state == UpdatePhase.newer ||
        state == UpdatePhase.downloading ||
        state == UpdatePhase.downloaded ||
        state == UpdatePhase.exported;
    final downloading = state == UpdatePhase.downloading;
    final completed =
        state == UpdatePhase.downloaded || state == UpdatePhase.exported;
    final desktop = model.target.windows;
    final failed = state == UpdatePhase.offline;
    final busy = state == UpdatePhase.checking;
    final label = completed
        ? '导出安装包'
        : isNew
        ? '下载更新'
        : busy
        ? '正在检查'
        : failed
        ? '重新检查'
        : '检查更新';
    final primary = GtButton.filled(
      key: const ValueKey('action'),
      onPressed: model.busy ? null : check,
      style: ButtonStyle(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 19, vertical: 9),
        ),
        backgroundColor: busy ? WidgetStatePropertyAll(c.actionPrimary) : null,
        foregroundColor: busy ? WidgetStatePropertyAll(c.onPrimary) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 19,
            child: Center(
              child: isNew
                  ? Icon(
                      completed
                          ? Icons.drive_folder_upload_outlined
                          : Icons.file_download_outlined,
                      size: 19,
                      color: c.onPrimary,
                    )
                  : busy
                  ? SizedBox.square(
                      dimension: 15,
                      child: CircularProgressIndicator(
                        color: c.onPrimary,
                        strokeWidth: 1.7,
                      ),
                    )
                  : GtIcon(GtIcons.cycle, size: 17, color: c.onPrimary),
            ),
          ),
          const SizedBox(width: 7),
          Text(
            label,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
    // 次要操作移到插画上方后，保留浅色或深色底，避免按钮文字与书页混在一起。
    Widget secondary(String text, VoidCallback? callback) => GtButton.outlined(
      style: ButtonStyle(
        backgroundColor: WidgetStatePropertyAll(
          c.surface.withValues(alpha: .94),
        ),
        side: WidgetStatePropertyAll(
          BorderSide(color: c.actionPrimary.withValues(alpha: .4)),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 19, vertical: 9),
        ),
      ),
      onPressed: callback,
      child: Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
    );
    final controls = downloading
        ? SizedBox(
            height: 48,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 142,
                  child: LinearProgressIndicator(
                    value: model.progress,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(8),
                    color: c.actionPrimary,
                    backgroundColor: c.actionPrimary.withValues(alpha: .18),
                  ),
                ),
                const SizedBox(width: 10),
                secondary('取消', model.cancel),
              ],
            ),
          )
        : completed
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              primary,
              if (!desktop) ...[
                const SizedBox(width: 10),
                secondary('安装', model.busy ? null : install),
              ],
            ],
          )
        : primary;
    final body = Column(
      key: const ValueKey('versionInfo'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          isNew
              ? '当前版本  v${model.version}'
              : failed
              ? '当前版本  ·  检查失败'
              : state == UpdatePhase.checked
              ? '当前版本  ·  暂无更新'
              : '当前版本',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            height: 1.4,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          downloading
              ? '正在下载  ${(model.progress * 100).floor()}%'
              : state == UpdatePhase.exported
              ? '已导出  $latest'
              : completed
              ? '已下载  $latest'
              : isNew
              ? '发现新版本  $latest'
              : 'v${model.version}',
          style: GtText.metric(c.textPrimary).copyWith(
            fontSize: isNew ? 22 : 32,
            fontWeight: FontWeight.w700,
            height: isNew ? 1.78 : 1.23,
            letterSpacing: isNew ? 0 : -.5,
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, b) {
        final wide = b.maxWidth >= 540;
        final inset = wide ? 26.0 : 20.0;
        // 所有状态共用右对齐位置，双按钮按一组排，切换时固定最右侧边缘。
        final actions = Align(
          heightFactor: 1,
          alignment: Alignment.centerRight,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: controls,
          ),
        );
        final color = dark ? const Color(0xff202d3e) : const Color(0xffe5eef8);
        return Container(
          key: const ValueKey('version'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [color, Color.lerp(color, c.surface, .48)!],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              Positioned(
                bottom: 0,
                right: 0,
                child: Image(
                  image: dark ? MainHeaderArt.dark : MainHeaderArt.light,
                  width: wide ? b.maxWidth * .68 : b.maxWidth * 1.14,
                  fit: BoxFit.fitWidth,
                  excludeFromSemantics: true,
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  compact
                      ? 8
                      : wide
                      ? 26
                      : 19,
                  inset,
                  compact
                      ? 8
                      : wide
                      ? 26
                      : 14,
                ),
                child: wide
                    ? Row(
                        children: [
                          Expanded(
                            flex: 11,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: body,
                              ),
                            ),
                          ),
                          Expanded(flex: 10, child: actions),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: body,
                          ),
                          SizedBox(height: compact ? 2 : 10),
                          actions,
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
