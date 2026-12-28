import 'package:flutter/material.dart';

import '../theme/gt_tokens.dart';
import 'gt_button.dart';
import 'gt_press_surface.dart';
import 'gt_dialog_art.dart';

export 'gt_dialog_art.dart' show GtDialogKind;

/// 依据实际操作指定颜色，不从“确定”等按钮文案猜测是否会删除数据。
enum GtDialogActionRole { primary, danger, neutral }

/// 确认框里的操作使用胶囊，主题编辑栏、勋章原有的按钮保持原样。
class GtDialogAction extends StatelessWidget {
  const GtDialogAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.role = GtDialogActionRole.neutral,
    this.filled = false,
    this.style,
  });

  final String label;
  final VoidCallback? onPressed;
  final GtDialogActionRole role;
  final bool filled;
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) {
    final dialog = context.findAncestorWidgetOfExactType<GtDialog>();
    if (dialog != null) {
      return _dialogButton(context, identical(dialog.actions.last, this));
    }
    final colors = context.gtColors;
    final color = switch (role) {
      GtDialogActionRole.primary => colors.actionPrimary,
      GtDialogActionRole.danger => colors.danger,
      GtDialogActionRole.neutral => colors.textPrimary,
    };
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: filled ? colors.onPrimary : color,
      backgroundColor: filled ? color : null,
      disabledForegroundColor: colors.textMuted,
      disabledBackgroundColor: filled ? colors.subtle : null,
    ).merge(style);
    return filled
        ? GtButton.filled(
            onPressed: onPressed,
            style: buttonStyle,
            child: Text(label),
          )
        : GtButton(
            onPressed: onPressed,
            style: buttonStyle,
            child: Text(label),
          );
  }

  Widget _dialogButton(BuildContext context, bool main) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = dark ? GtColors.dark : GtColors.light;
    final danger = role == GtDialogActionRole.danger;
    final solid = main && (role != GtDialogActionRole.neutral || filled);
    final normal = dark ? GtPalette.dialogNeutralDark : GtPalette.dialogNeutral;
    final emphasized = danger ? colors.danger : colors.actionPrimary;
    final fill = onPressed == null
        ? colors.subtle
        : solid
        ? emphasized
        : danger
        ? (dark ? GtPalette.dialogDangerSoftDark : GtPalette.dialogDangerSoft)
        : normal;
    final foreground = onPressed == null
        ? colors.textMuted
        : solid
        ? colors.onPrimary
        : danger
        ? colors.danger
        : colors.textPrimary;
    return GtButton.raw(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(GtRadius.pill),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: GtPressSurface(
          enabled: onPressed != null,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(GtRadius.pill),
          ),
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: foreground,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 通用确认框。弹窗的返回值、表单校验和数据操作仍由调用处决定。
class GtDialog extends StatelessWidget {
  const GtDialog({
    super.key,
    required this.kind,
    required this.title,
    this.content,
    required this.actions,
  });

  final GtDialogKind kind;
  final Widget title;
  final Widget? content;
  final List<GtDialogAction> actions;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final surface = dark ? GtPalette.dialogDark : GtPalette.dialog;
    final colors = dark ? GtColors.dark : GtColors.light;
    final accent = kind.color(dark);
    final compact = MediaQuery.sizeOf(context).width < 326;
    final radius = compact ? 66.0 : 98.0;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: Colors.black38,
      constraints: const BoxConstraints(maxWidth: 370),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          left: Radius.circular(radius),
          right: const Radius.circular(20),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color.alphaBlend(
                      accent.withValues(alpha: dark ? .14 : .08),
                      surface,
                    ),
                    surface,
                  ],
                  stops: const [0, .37],
                ),
              ),
            ),
          ),
          Positioned(
            left: compact ? 6 : 12,
            top: 0,
            bottom: 0,
            child: Center(
              child: SizedBox.square(
                dimension: compact ? 56 : 80,
                child: CustomPaint(
                  painter: GtDialogArt(kind: kind, dark: dark),
                ),
              ),
            ),
          ),
          // 竖屏弹键盘或短横屏时整块内容可滚动，长标题和错误信息不截断。
          SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.fromLTRB(
              compact ? 68 : 101,
              22,
              compact ? 14 : 20,
              16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  namesRoute: true,
                  header: true,
                  child: DefaultTextStyle(
                    style: Theme.of(context).textTheme.titleMedium!.copyWith(
                      fontSize: 18,
                      height: 1.4,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                    child: title,
                  ),
                ),
                if (content != null) ...[
                  const SizedBox(height: 9),
                  DefaultTextStyle(
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                      color: colors.textSecondary,
                      fontSize: 14,
                      height: 1.6,
                    ),
                    child: content!,
                  ),
                ],
                const SizedBox(height: 14),
                LayoutBuilder(
                  builder: (context, box) {
                    final itemWidth = (box.maxWidth - 10) / 2;
                    final size = MediaQuery.textScalerOf(context).scale(14);
                    if (actions.length == 1) return actions.single;
                    // 长选项和放大的字号使用上下两行，保留原操作顺序。
                    if (actions.any(
                      (a) => a.label.length * size + 22 > itemWidth,
                    )) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: actions,
                      );
                    }
                    return Row(
                      spacing: 10,
                      children: [for (final a in actions) Expanded(child: a)],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
