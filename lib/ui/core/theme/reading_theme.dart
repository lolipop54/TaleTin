import 'reading_background_texture.dart';

import 'package:flutter/material.dart';

import '../../../domain/models/annotation.dart';
import '../../../domain/models/custom_reading_theme.dart';
import 'gt_tokens.dart';

part 'reading_theme_presets.dart';

/// 阅读主题：内置纸色固定，自定义纸色按应用外观解析。
/// 值来源：设计文档 9.2 阅读主题表。
class ReadingTheme {
  const ReadingTheme(
    this.name,
    this.label,
    this.background,
    this.primary,
    this.secondary, {
    this.texture,
    this.isNight = false,
    this.link,
    this._base,
  });
  static const paper = ReadingTheme(
    'paper',
    '纸白',
    Color(0xFFF1EDE7),
    Color(0xFF232425),
    Color(0xFF636669),
  );
  static const white = ReadingTheme(
    'white',
    '明亮',
    Color(0xFFFCFBFA),
    Color(0xFF232425),
    Color(0xFF636669),
  );
  static const green = ReadingTheme(
    'green',
    '护眼',
    Color(0xFFE5EDDF),
    Color(0xFF283429),
    Color(0xFF586650),
  );
  static const night = ReadingTheme(
    'night',
    '夜间',
    Color(0xFF121314),
    Color(0xFFEFEBE6),
    Color(0xFF9EA1A4),
    isNight: true,
  );
  static const values = [...readingThemePresets, paper, white, green, night];
  static bool reservedLabel(String label) =>
      label == '柔和' || values.any((t) => t.label == label.trim());

  factory ReadingTheme.custom(CustomReadingTheme item, {required bool dark}) {
    final colors = dark ? item.dark : item.light;
    Color rgb(int value) => Color(0xff000000 | value);
    final ink = rgb(colors.text), background = rgb(colors.background);
    return ReadingTheme(
      item.id,
      item.label,
      background,
      ink,
      Color.lerp(ink, background, .23)!,
      isNight: dark,
      link: rgb(colors.link),
    );
  }
  final Color? link;
  final bool isNight;
  final ReadingTheme? _base;
  final String name;
  final ReadingBackgroundTexture? texture;
  String get backgroundId => texture?.id ?? 'solid';
  ReadingTheme get base => _base ?? this;
  ReadingTheme withBackground(ReadingBackgroundTexture? image) => image == null
      ? base
      : ReadingTheme(
          name,
          label,
          background,
          primary,
          secondary,
          texture: image,
          base: base,
          link: link,
          isNight: isNight,
        );
  @override
  bool operator ==(Object other) =>
      other is ReadingTheme &&
      other.name == name &&
      other.label == label &&
      other.background == background &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.link == link &&
      other.isNight == isNight &&
      identical(other.texture, texture);
  @override
  int get hashCode => Object.hash(
    name,
    label,
    background,
    primary,
    secondary,
    link,
    isNight,
    texture,
  );
  @override
  String toString() => 'ReadingTheme($name,$backgroundId)';

  /// 原书排版兼容面板的四个旧选项。
  static const displayOrder = [white, paper, green, night];

  /// 色块中显示的主题名称。
  final String label;
  final Color background;
  final Color primary;
  final Color secondary;

  Color get speechHighlight =>
      isNight ? GtPalette.speechDark : GtPalette.annotationYellow;

  /// 阅读页脚手架状态栏图标的亮度
  Brightness get overlayBrightness =>
      isNight ? Brightness.dark : Brightness.light;

  /// 面板与正文共用底色和文字色，输入区、边界保留必要的明暗区别。
  GtColors get controlsColors => _controlPalettes[base] ??= _controls();

  GtColors _controls() {
    final colors = isNight ? GtColors.dark : GtColors.light;
    final accent = _readableInk(colors.actionPrimary, background);
    return colors.copyWith(
      canvas: background,
      surface: background,
      subtle: Color.lerp(background, primary, .07),
      textPrimary: primary,
      textSecondary: secondary,
      textMuted: secondary,
      borderSubtle: Color.lerp(background, primary, .18),
      borderControl: Color.lerp(background, primary, .55),
      actionPrimary: accent,
      focus: accent,
      onPrimary: _contrast(accent, colors.onPrimary) >= 4.5
          ? colors.onPrimary
          : background,
    );
  }
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + .05;
  final y = b.computeLuminance() + .05;
  return x > y ? x / y : y / x;
}

/// 面板选中项和卡片按钮共用。只在文字不够清楚时调整明暗，
/// 按实际绘制的 8 位色值寻找改动最小的一档。
Color _readableInk(Color accent, Color paper) {
  if (_contrast(accent, paper) >= 4.5) return accent;
  final end = _contrast(Colors.black, paper) >= 4.5
      ? Colors.black
      : Colors.white;
  var low = 0, high = 255;
  Color at(int step) => Color(Color.lerp(accent, end, step / 255)!.toARGB32());
  while (high - low > 1) {
    final mid = (low + high) ~/ 2;
    if (_contrast(at(mid), paper) >= 4.5) {
      high = mid;
    } else {
      low = mid;
    }
  }
  return at(high);
}

/// 书签、想法、全文搜索共用。按当前阅读区域的主题缓存，避免滚动时
/// 每张卡片都重新计算配色，也不长期持有已切换掉的自定义主题。
class ReadingCardColors {
  static final _cache = Expando<ReadingCardColors>();

  static ReadingCardColors of(BuildContext context) {
    final theme = Theme.of(context);
    return _cache[theme] ??= ReadingCardColors._(
      context.gtColors,
      theme.brightness == Brightness.dark,
    );
  }

  ReadingCardColors._(GtColors colors, bool dark) {
    final ink = colors.textPrimary;
    surface = Color.lerp(
      colors.surface,
      const Color(0xff888888),
      dark ? .052 : .036,
    )!;
    border = ink.withValues(alpha: dark ? .065 : .057);
    shadow = Colors.black.withValues(alpha: dark ? .06 : .016);
    thought = Color.lerp(colors.textSecondary, surface, dark ? 0 : .07)!;
    activeSurface = Color.lerp(surface, Colors.black, dark ? .32 : .09)!;
    delete = _readableInk(colors.danger, colors.surface);
    matchBackground = colors.actionPrimary.withValues(alpha: dark ? .19 : .12);
    highlightOpacity = dark ? .24 : .58;
  }

  late final Color surface, activeSurface, border, shadow, thought;
  late final Color delete, matchBackground;
  late final double highlightOpacity;
}

// 背景图片与纸张共用控件配色；删除自定义主题后不长期持有它。
final _controlPalettes = Expando<GtColors>();
const ReadingTheme kDefaultReadingTheme = inkPaperTheme;

/// 标注、选文菜单和笔记列表共用同一组底色。
const Color kHighlightYellow = GtPalette.annotationYellow;
const Color kHighlightBlue = GtPalette.annotationBlue;
const Color kHighlightGreen = GtPalette.annotationGreen;

// 翻页、滚动和选文拖动时共用相同的底色，保持原有 40% 不透明度。
final Color kSelectionHighlight = kHighlightBlue.withAlpha(0x66);

/// 没有底色的「文字笔记」用的淡灰标签底色
const Color kHighlightGray = GtPalette.annotationGray;

/// 标注保存的颜色名 → 底色。
///
/// 数据库里存的是名字（yellow/blue/green），深浅主题各自映射，
/// 编辑器色板与笔记列表都用这一份，避免两处色值走偏。
Color highlightColorOf(AnnotationColor? color) => switch (color) {
  AnnotationColor.yellow => kHighlightYellow,
  AnnotationColor.blue => kHighlightBlue,
  AnnotationColor.green => kHighlightGreen,
  null => kHighlightGray,
};

/// 持久高亮铺在正文下面时的底色：色板同源、加透明度。
///
/// 文字要能压在上面看清，所以不用色板的不透明色；深色主题下正文底色本来就深，
/// 半透明的高亮仍然看得见（设计文档 9.6 的颜色按名字存、随主题映射）。
Color pageHighlightColorOf(AnnotationColor? color) =>
    highlightColorOf(color).withValues(alpha: 0.45);

/// 正文里链接的颜色（设计文档 9.2 的 color.action.primary，浅/深两套）。
///
/// 原书排版模式把它注入 WebView 覆盖原书的链接色——夜间主题下仍要看得清。
Color readingLinkColor(ReadingTheme theme) =>
    theme.link ??
    (theme.isNight
        ? GtColors.dark.actionPrimary
        : GtColors.light.actionPrimary);

/// `#RRGGBB` 形式的颜色值（注入 WebView 的 CSS 用）。
String hexOf(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
