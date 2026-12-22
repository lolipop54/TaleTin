import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/diagnostics/app_errors.dart';
import '../../../../platform/channels/appreciation_image.dart';
import '../../../../platform/channels/preset_fonts.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/brush_section_title.dart';
import '../../../core/widgets/gt_app_bar.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';
import '../widgets/appreciation_paper.dart';
import '../widgets/windows_settings_layout.dart';

class AppreciationView extends StatefulWidget {
  const AppreciationView({super.key, this.save = AppreciationImage.save});

  static const day = AssetImage('assets/appreciation/light.webp');
  static const night = AssetImage('assets/appreciation/dark.webp');
  static const poster = AssetImage(AppreciationImage.asset);
  static const _font = 'gt-preset-lxgwwenkai';

  final Future<String?> Function() save;

  static Future<AppreciationView> prepare(BuildContext context) async {
    // 仅在点入口后解码。两种插画一起准备，切换主题时纸色和窗景同时变化。
    Object? failure;
    await Future.wait([
      for (final asset in [day, night, poster, BrushSectionTitle.stroke])
        precacheImage(asset, context, onError: (error, _) => failure = error),
    ]);
    if (failure != null) throw failure!;
    if (PresetFonts.included) PresetFonts.prepare(_font);
    return const AppreciationView();
  }

  @override
  State<AppreciationView> createState() => _AppreciationViewState();
}

class _AppreciationViewState extends State<AppreciationView> {
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final path = await widget.save();
      if (!mounted || path == null) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('赞赏码已保存到 $path')));
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '赞赏码保存失败', notify: false);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('赞赏码保存失败，请检查保存位置和剩余空间后重试')),
          );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final desktop = WindowsSettingsPane.contains(context);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return Scaffold(
      appBar: const GtAppBar.settings(title: Text('赞赏作者')),
      body: SafeArea(
        child: CallbackShortcuts(
          bindings: {
            if (desktop)
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.of(context).maybePop(),
          },
          child: Focus(
            autofocus: desktop,
            child: LayoutBuilder(
              builder: (context, box) {
                final margin = box.maxWidth < 376 ? 14.0 : 20.0;
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(margin, 8, margin, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: 736 * scale.clamp(1, 1.6),
                      ),
                      child: LayoutBuilder(
                        builder: (context, paper) {
                          final wide = paper.maxWidth >= 568 * scale;
                          final small = paper.maxWidth < 336;
                          return AppreciationPaper(
                            wide: wide,
                            dark: dark,
                            illustration: AspectRatio(
                              aspectRatio: wide ? 3.35 : 1000 / 414,
                              child: Image(
                                image: dark
                                    ? AppreciationView.night
                                    : AppreciationView.day,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                excludeFromSemantics: true,
                              ),
                            ),
                            letter: _Letter(
                              wide: wide,
                              small: small,
                              dark: dark,
                            ),
                            code: _Code(
                              wide: wide,
                              small: small,
                              dark: dark,
                              save: _saving ? null : _save,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Letter extends StatelessWidget {
  const _Letter({required this.wide, required this.small, required this.dark});
  final bool wide, small, dark;

  @override
  Widget build(BuildContext context) {
    final colors = dark ? GtPalette.letterDark : GtPalette.letterLight;
    final spacing = wide ? 15.0 : 11.0;
    final style = TextStyle(
      fontFamily: PresetFonts.included ? AppreciationView._font : null,
      fontSize: wide ? 18 : 16,
      height: wide
          ? 1.88
          : small
          ? 1.65
          : 1.75,
      letterSpacing: .2,
      color: colors.ink,
    );
    return Padding(
      padding: wide
          ? const EdgeInsets.fromLTRB(32, 26, 32, 28)
          : EdgeInsets.fromLTRB(small ? 18 : 20, 15, small ? 18 : 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: -3,
                right: -12,
                bottom: 0,
                height: 13,
                child: ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (bounds) => LinearGradient(
                    colors: [
                      colors.brush.withValues(alpha: dark ? .44 : .6),
                      colors.brush.withValues(alpha: dark ? .28 : .3),
                    ],
                  ).createShader(bounds),
                  child: const Image(
                    image: BrushSectionTitle.stroke,
                    fit: BoxFit.fill,
                    excludeFromSemantics: true,
                  ),
                ),
              ),
              Text(
                '给读到这里的你',
                style: style.copyWith(
                  fontSize: wide ? 25 : 22,
                  height: 1.5,
                  fontWeight: FontWeight.w600,
                  color: colors.title,
                ),
              ),
            ],
          ),
          SizedBox(height: spacing),
          Text(
            '为了把排版调好，我反复测试了几百本书。只要你翻开喜欢的那一本，'
            '看到的还是它原来的样子，读起来也舒服，我就觉得多试几遍都值得。',
            style: style,
          ),
          SizedBox(height: spacing),
          Text('你用 TaleTin 读书，我就很开心了。要是想请我喝杯咖啡，先谢谢你啦。', style: style),
          SizedBox(height: wide ? 16 : 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: Text(
                  '罐头',
                  style: style.copyWith(
                    fontSize: wide ? 24 : 21,
                    color: colors.signature,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              CustomPaint(
                size: const Size(24, 23),
                painter: _Heart(colors.heart),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Heart extends CustomPainter {
  const _Heart(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(12, 19)
      ..cubicTo(7, 16, -2, 9, 3, 6)
      ..quadraticBezierTo(7, 2, 11, 10)
      ..cubicTo(12, 3, 21, -2, 21, 4)
      ..cubicTo(22, 9, 18, 13, 11, 20);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_Heart oldDelegate) => oldDelegate.color != color;
}

class _Code extends StatelessWidget {
  const _Code({
    required this.wide,
    required this.small,
    required this.dark,
    required this.save,
  });
  final bool wide, small, dark;
  final VoidCallback? save;

  @override
  Widget build(BuildContext context) {
    final colors = dark ? GtPalette.letterDark : GtPalette.letterLight;
    final gap = wide
        ? 14.0
        : small
        ? 10.0
        : 11.0;
    return Padding(
      padding: wide
          ? const EdgeInsets.symmetric(horizontal: 18, vertical: 25)
          : const EdgeInsets.fromLTRB(20, 18, 20, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '微信赞赏码',
            style: TextStyle(
              fontSize: 14,
              height: 1.5,
              color: context.gtColors.textSecondary,
            ),
          ),
          SizedBox(height: gap),
          GtButton.raw(
            borderRadius: BorderRadius.circular(16),
            onPressed: () => showDialog<void>(
              context: context,
              barrierColor: Colors.black.withValues(alpha: .76),
              builder: (_) => const _PosterDialog(),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: wide ? 190 : 174,
                // 取原图 (296,140,560,560)。超出方框的 592 像素中，左侧留 296、上方留 140。
                child: const AspectRatio(
                  aspectRatio: 1,
                  child: FractionallySizedBox(
                    alignment: Alignment(0, 2 * 140 / 592 - 1),
                    widthFactor: 1152 / 560,
                    heightFactor: 1152 / 560,
                    child: Image(
                      image: AppreciationView.poster,
                      filterQuality: FilterQuality.medium,
                      semanticLabel: '查看微信赞赏码原图',
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: gap),
          GtButton.tonal(
            onPressed: save,
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: small ? 14 : 24, vertical: 10),
              ),
              foregroundColor: WidgetStatePropertyAll(colors.label),
              backgroundColor: WidgetStatePropertyAll(colors.button),
              shape: const WidgetStatePropertyAll(StadiumBorder()),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.file_download_outlined, size: 18),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '保存赞赏码',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PosterDialog extends StatelessWidget {
  const _PosterDialog();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              GtButton.icon(
                onPressed: () => Navigator.of(context).pop(),
                tooltip: '关闭原图',
                showTooltipOnWindows: false,
                icon: const GtIcon(
                  GtIcons.close,
                  size: 24,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Flexible(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: InteractiveViewer(
                    child: const Image(
                      image: AppreciationView.poster,
                      fit: BoxFit.contain,
                      semanticLabel: '罐头的微信赞赏码',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
