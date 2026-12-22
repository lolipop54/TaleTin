import 'package:flutter/material.dart';

/// 全局设计 Token（值来源：docs/设计文档.md 9.2–9.5 节）。
///
/// 颜色与动效通过 ThemeExtension 挂到 ThemeData 上，
/// Widget 里用 `context.gtColors` / `context.gtMotion` 读取，禁止散落硬编码色值。

/// 共用配色按用途命名，调整色值时不必随具体色相更改名称。
/// 深色主题单独提供主色和已读标签色；其它界面颜色见下方 GtColors。
abstract final class GtPalette {
  // 两端共用「轻提亮」蓝色色阶，组件只引用下方按用途命名的颜色。
  static const _blue100 = Color(0xffe4edf7);
  static const _blue200 = Color(0xffcbddef);
  static const _blue300 = Color(0xffa9c5e5);
  static const _blue400 = Color(0xff83aad8);
  static const _blue500 = Color(0xff5f90c7);
  static const _blue600 = Color(0xff4871a5);
  static const _blue700 = Color(0xff395d88);
  static const _blue800 = Color(0xff2c4666);
  static const _blue900 = Color(0xff1e334c);

  static const primary = _blue600;
  static const primaryDark = _blue300;
  static const windowsNavSelectedLight = _blue700;
  // Material 的旧控件仍会读取浅、深主色和次级标题底色。
  static const primaryLightTone = _blue200;
  static const primaryDeepTone = _blue700;
  static const primarySoftTone = _blue100;
  static const primarySoftToneDark = _blue900;

  // 赞赏短笺的纸色与日景、夜景插画底部的渐变终点一致。
  static const letterLight = (
    paper: Color(0xfffffcf6),
    outline: Color(0xffeadfce),
    seam: Color(0xffd5c7b4),
    ink: Color(0xff44372f),
    title: Color(0xff333337),
    brush: Color(0xffecc47a),
    signature: Color(0xff3a5a7b),
    heart: Color(0xffc36b4c),
    button: _blue100,
    label: Color(0xff315781),
  );
  static const letterDark = (
    paper: Color(0xff222b36),
    outline: Color(0xff384651),
    seam: Color(0xff4b5b6c),
    ink: Color(0xffe4e2df),
    title: Color(0xfffff1d5),
    brush: Color(0xffedb760),
    signature: Color(0xffc4dafe),
    heart: Color(0xffed997a),
    button: _blue800,
    label: Color(0xffd2e6ff),
  );

  // 选文和已保存的蓝色标注沿用原色，避免随应用主色变化。
  static const annotationBlue = Color(0xffacc1da);
  static const annotationYellow = Color(0xfff1d9a0);
  static const annotationGreen = Color(0xffbfdaca);
  static const annotationGray = Color(0xffebeced);
  static const speechDark = Color(0xff534129);

  // 书籍的纸边、折角与投影由两端的书架共用，封面图片本身保留原色。
  static const bookShadow = Color(0x70212a32);
  static const bookPaper = Color(0xfffcfbf9);
  static const bookPaperDark = Color(0xffb9b8b2);
  static const bookEdge = Color(0xffd7d6d3);
  static const bookEdgeDark = Color(0xff757576);
  static const foldShadow = Color(0x360d131b);

  /// 浅色页面底色，以及底部导航与系统底部安全区的底色。
  static const background = Color(0xfff6f6f6);
  static const navigationBackground = Color(0xffffffff);

  /// 深底提示区的文字和背景；背景也用于书签阴影。
  static const inverseText = Color(0xffded6cb);
  static const inverseBackground = Color(0xff3b3d3f);

  /// 列表等处的已读文字，网格封面上方另用成对的底色和文字色。
  static const completed = Color(0xff8a5945);
  static const completedDark = Color(0xffd8aa91);

  static ({Color fill, Color label}) shelfProgress({
    required bool dark,
    required bool finished,
    required bool unread,
  }) => switch ((dark, finished, unread)) {
    (false, true, _) => const (fill: Color(0xff976d59), label: Colors.white),
    (false, false, true) => const (
      fill: Color(0xff69747f),
      label: Colors.white,
    ),
    (false, false, false) => const (
      fill: Color(0xff4a72a0),
      label: Colors.white,
    ),
    (true, true, _) => const (
      fill: Color(0xffc9a18a),
      label: Color(0xff291d19),
    ),
    (true, false, true) => const (
      fill: Color(0xff9ea4ab),
      label: Color(0xff151d26),
    ),
    (true, false, false) => const (
      fill: Color(0xff98bade),
      label: Color(0xff172a40),
    ),
  };

  // 第一档表示当天未阅读，沿用中性灰。日期方格和图例读取同一组颜色。
  static const calendarHeat = [
    Color(0xfff1f2f3),
    _blue100,
    _blue200,
    _blue300,
    _blue500,
  ];
  static const calendarHeatDark = [
    Color(0xff292a2c),
    _blue900,
    _blue800,
    _blue600,
    _blue400,
  ];
  static const roundAction = Color(0xffe3e5e8);
  static const roundActionDark = Color(0xff2d3034);
  static const coverBadge = Color(0xff747571);
  static const coverBadgeDark = Color(0xff626360);

  /// 胶囊底色与文字成对使用，选中项在深、浅背景上都保持足够对比度。
  static ({Color fill, Color label}) shelfChip({
    required bool dark,
    required bool selected,
  }) => switch ((dark, selected)) {
    (_, true) => const (fill: _blue600, label: Colors.white),
    (false, false) => const (fill: Color(0xffe9ebee), label: Color(0xff515861)),
    (true, false) => const (fill: Color(0xff24272b), label: Color(0xffc1c4c9)),
  };

  // 对话框与纸色无关，在阅读页也沿用相同的明暗底色。
  static const dialog = Color(0xfffffefd);
  static const dialogDark = Color(0xff24272b);
  static const dialogPaperDark = Color(0xff292b31);
  static const dialogNeutral = Color(0xffebeef1);
  static const dialogNeutralDark = Color(0xff383c42);
  static const dialogSun = Color(0xffd9a371);

  // 松绿、陶红和琥珀色在图标、弹窗、状态标签与表单之间共用。
  static const success = Color(0xff467261);
  static const successDark = Color(0xff97c6b2);
  static const warning = Color(0xff89602f);
  static const warningDark = Color(0xffddb77e);
  static const danger = Color(0xffa05249);
  static const dangerDark = Color(0xffe5a198);
  static final dialogDangerSoft = Color.alphaBlend(
    danger.withValues(alpha: .11),
    dialog,
  );
  static final dialogDangerSoftDark = Color.alphaBlend(
    dangerDark.withValues(alpha: .17),
    dialogDark,
  );
}

/// 语义颜色 Token。
class GtColors extends ThemeExtension<GtColors> {
  const GtColors({
    required this.canvas,
    required this.surface,
    required this.subtle,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.borderSubtle,
    required this.borderControl,
    required this.actionPrimary,
    required this.onPrimary,
    required this.success,
    required this.warning,
    required this.danger,
    required this.focus,
    required this.scrim,
  });

  /// 页面底色 color.bg.canvas
  final Color canvas;

  /// 卡片、面板 color.bg.surface
  final Color surface;

  /// 分组标签、输入背景 color.bg.subtle
  final Color subtle;

  /// 标题、主文字
  final Color textPrimary;

  /// 次要说明
  final Color textSecondary;

  /// 可阅读的辅助信息
  final Color textMuted;

  /// 装饰分隔
  final Color borderSubtle;

  /// 必须可识别的输入/控件边界
  final Color borderControl;

  /// 主按钮/链接/选中状态
  final Color actionPrimary;

  /// 主按钮文字
  final Color onPrimary;

  /// 成功状态
  final Color success;

  /// 兼容性提示
  final Color warning;

  /// 删除、失败
  final Color danger;

  /// 输入控件焦点
  final Color focus;

  /// 模态遮罩
  final Color scrim;

  static const light = GtColors(
    canvas: GtPalette.background,
    surface: Color(0xFFFCFBFA),
    subtle: Color(0xFFEBECED),
    textPrimary: Color(0xFF232425),
    textSecondary: Color(0xFF4F5254),
    textMuted: Color(0xFF636669),
    borderSubtle: Color(0xFFD7D9DA),
    borderControl: Color(0xFF74787C),
    actionPrimary: GtPalette.primary,
    onPrimary: Color(0xFFFCFBFA),
    success: GtPalette.success,
    warning: GtPalette.warning,
    danger: GtPalette.danger,
    focus: GtPalette.primary,
    scrim: Color(0x66141415),
  );

  static const dark = GtColors(
    canvas: Color(0xFF121314),
    surface: Color(0xFF1E1F20),
    subtle: Color(0xFF2A2B2D),
    textPrimary: Color(0xFFEFEBE6),
    textSecondary: Color(0xFFC1BBB3),
    textMuted: Color(0xFF9EA1A4),
    borderSubtle: Color(0xFF3E4042),
    borderControl: Color(0xFF8B8F92),
    actionPrimary: GtPalette.primaryDark,
    onPrimary: Color(0xFF121314),
    success: GtPalette.successDark,
    warning: GtPalette.warningDark,
    danger: GtPalette.dangerDark,
    focus: GtPalette.primaryDark,
    scrim: Color(0x990A0A0B),
  );

  @override
  GtColors copyWith({
    Color? canvas,
    Color? surface,
    Color? subtle,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? borderSubtle,
    Color? borderControl,
    Color? actionPrimary,
    Color? onPrimary,
    Color? success,
    Color? warning,
    Color? danger,
    Color? focus,
    Color? scrim,
  }) {
    return GtColors(
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      subtle: subtle ?? this.subtle,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderControl: borderControl ?? this.borderControl,
      actionPrimary: actionPrimary ?? this.actionPrimary,
      onPrimary: onPrimary ?? this.onPrimary,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      focus: focus ?? this.focus,
      scrim: scrim ?? this.scrim,
    );
  }

  @override
  GtColors lerp(GtColors? other, double t) {
    if (other == null) return this;
    return GtColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      subtle: Color.lerp(subtle, other.subtle, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      borderControl: Color.lerp(borderControl, other.borderControl, t)!,
      actionPrimary: Color.lerp(actionPrimary, other.actionPrimary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      focus: Color.lerp(focus, other.focus, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}

/// 动效 Token（motion.fast/normal/panel 与曲线）。
class GtMotion extends ThemeExtension<GtMotion> {
  // 首屏书籍均分起步时间，书库再大也不延长动画。
  static const shelfBookRise = Duration(milliseconds: 360);
  static const shelfBookFade = Duration(milliseconds: 200);
  static const shelfStartSpread = Duration(milliseconds: 256);
  static const windowsShelfStartSpread = Duration(milliseconds: 296);

  const GtMotion({
    this.fast = const Duration(milliseconds: 120),
    this.normal = const Duration(milliseconds: 220),
    this.panelIn = const Duration(milliseconds: 300),
    this.panelExit = const Duration(milliseconds: 220),
    this.curveStandard = Curves.easeInOutCubic,
    this.curveEnter = Curves.easeOutCubic,
  });

  /// 按压、选中反馈
  final Duration fast;

  /// 控制栏显隐、主题淡入
  final Duration normal;

  /// 底部面板进入
  final Duration panelIn;

  /// 底部面板退出
  final Duration panelExit;

  /// 常规过渡
  final Curve curveStandard;

  /// 入场
  final Curve curveEnter;

  @override
  GtMotion copyWith({
    Duration? fast,
    Duration? normal,
    Duration? panelIn,
    Duration? panelExit,
    Curve? curveStandard,
    Curve? curveEnter,
  }) {
    return GtMotion(
      fast: fast ?? this.fast,
      normal: normal ?? this.normal,
      panelIn: panelIn ?? this.panelIn,
      panelExit: panelExit ?? this.panelExit,
      curveStandard: curveStandard ?? this.curveStandard,
      curveEnter: curveEnter ?? this.curveEnter,
    );
  }

  @override
  GtMotion lerp(GtMotion? other, double t) {
    if (other == null) return this;
    double ms(Duration a, Duration b) =>
        a.inMilliseconds + (b.inMilliseconds - a.inMilliseconds) * t;
    return GtMotion(
      fast: Duration(milliseconds: ms(fast, other.fast).round()),
      normal: Duration(milliseconds: ms(normal, other.normal).round()),
      panelIn: Duration(milliseconds: ms(panelIn, other.panelIn).round()),
      panelExit: Duration(milliseconds: ms(panelExit, other.panelExit).round()),
    );
  }

  static const light = GtMotion();
}

/// 间距 Token：space.1/2/3/4/5/6/8/12。
abstract final class GtSpacing {
  static const double s0 = 2;
  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12;
  static const double s4 = 16;
  static const double s5 = 20;
  static const double s6 = 24;
  static const double s8 = 32;
  static const double s12 = 48;
}

/// 圆角 Token。
abstract final class GtRadius {
  static const double cover = 4;
  static const double control = 10;
  static const double card = 16;
  static const double dialog = 8;
  static const double sheet = 24;
  static const double pill = 999;
}

abstract final class GtSliderSize {
  static const double thumbRadiusSmall = 16;
  static const double trackThicknessSmall = 24;
  static const double thumbRadiusLarge = 20;
  static const double trackThicknessLarge = 36;
}

/// 组件尺寸 Token。
abstract final class GtSize {
  static const double mainPageTitle = 25;
  static const double mainTitleLineHeight = 1.25;

  /// 扣除主导航和页边距后，桌面设置与统计可以并排展示两列的最小宽度。
  static const double desktopTwoColumnMinWidth = 760;

  /// 手机横屏统计两列的下限，扣除列间距后给右侧年历约 342 个逻辑像素。
  static const double mobileStatisticsTwoColumnMinWidth = 600;

  /// 图标
  static const double iconSmall = 18;
  static const double iconNormal = 24;

  /// 最小触摸目标
  static const double touchMin = 48;

  /// 导航
  static const double appBarHeight = 56;
  static const double bottomNavHeight = 64;

  /// 封面宽高比：按 UI 参考图实测校准为 0.71（接近 1:√2），比 2:3 略矮
  static const double coverAspectRatio = 0.71;

  // 每层露出整本宽度的 2%，封面正面仍按 0.71 计算高度。
  static const int bookPageLayers = 2;
  static const double bookFaceFraction = 1 - bookPageLayers * .02;
  static const double shelfBookRatio = coverAspectRatio / bookFaceFraction;
  static const double listBookWidth = 82;
  static const double shelfEntryOffset = 32;

  /// 书架网格
  static const double shelfMinItemWidth = 86;
  static const double shelfColumnGap = 16;
  static const double shelfRowGap = 24;
  static const double shelfPagePadding = 20;

  /// 阅读正文最大宽度
  static const double readingMaxWidth = 720;
}

/// 阅读页点击分区（设计文档 2.4）：左右翻页、中间唤出控制栏。
///
/// 简化排版与「原书排版」两套阅读区共用这份口径，避免两边各写一套比例后走偏。
/// 左侧 35% 上一页，中间 30% 控制面板，右侧 35% 下一页。
abstract final class GtReadingTapZones {
  /// 小于这个比例 → 上一页
  static const double previousEdge = 0.35;

  /// 大于这个比例 → 下一页；两者之间 → 唤出控制栏
  static const double nextEdge = 0.65;
}

extension GtColorsContext on BuildContext {
  GtColors get gtColors =>
      Theme.of(this).extension<GtColors>() ?? GtColors.light;
  GtMotion get gtMotion =>
      Theme.of(this).extension<GtMotion>() ?? GtMotion.light;
}
