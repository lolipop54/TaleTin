/// 阅读排版设置（设计文档 9.3）。
///
/// 这里保存阅读排版参数，以及全局字体的应用范围：字号、行高、段距、页边距、首行缩进、字体，
/// 以及排版模式（简化 / 原书）。
/// 阅读主题只是换颜色，不进分页缓存键，换主题不重排（设计文档 6.4）。
library;

export 'reader_page_margins.dart';

import 'reader_page_margins.dart';
import 'book.dart';
import 'custom_reading_theme.dart';

/// 排版模式（设计文档 2.4「排版模式」）。
///
/// - [simplified]：简化排版，Flutter 自研分页（电子书默认）；
/// - [original]：原书排版，WebView 按原书 CSS 渲染。
///
/// EPUB、MOBI、AZW3 可选原书排版；PDF 对应原页模式，TXT 不显示此开关。
enum ReadingLayoutMode {
  simplified('simplified'),
  original('original');

  const ReadingLayoutMode(this.code);

  // Android 打包也只在显式传 true 时加入原书排版专用内容。
  static const originalIncluded = bool.fromEnvironment(
    'GT_INCLUDE_ORIGINAL_LAYOUT',
  );

  final String code;

  /// 只限制电子书的原书排版。PDF 的 original 代表原页模式。
  /// 保存值保持原样，供重新启用原书排版的构建使用。
  ReadingLayoutMode forBuild({required bool pdf}) =>
      originalIncluded || pdf ? this : simplified;

  /// 解码：旧数据缺少字段或值不认识时，使用对应格式的默认模式。
  static ReadingLayoutMode fromCode(
    Object? code, {
    ReadingLayoutMode fallback = simplified,
  }) => values.firstWhere((mode) => mode.code == code, orElse: () => fallback);

  /// 是否用 WebView 渲染原书样式
  bool get isOriginal => this == ReadingLayoutMode.original;
}

/// 点按和拖动共用的翻页方式；独立于分页与排版模式。
enum PageTurnEffect {
  none('无动画'),
  slide('平移翻页'),
  cover('覆盖翻页'),
  curl('仿真翻页'),
  scroll('滚动'),
  inkWash('焚书坑儒');

  const PageTurnEffect(this.label);
  final String label;
  static const pdfFreeViewEffects = [slide, scroll];
  static const basicEffects = [none, slide, cover, curl, scroll];
  // 安卓和 Windows 的简化排版在仿真之后提供焚书坑儒，沿用已保存的 inkWash 值。
  static const simplifiedEffects = [none, slide, cover, curl, inkWash, scroll];

  PageTurnEffect forPdfFreeView() =>
      this == PageTurnEffect.scroll ? this : PageTurnEffect.slide;

  static PageTurnEffect fromCode(
    Object? code, {
    PageTurnEffect fallback = PageTurnEffect.curl,
  }) =>
      values.firstWhere((value) => value.name == code, orElse: () => fallback);
}

enum ReaderWritingMode {
  book('按书籍'),
  horizontal('横排'),
  vertical('竖排');

  const ReaderWritingMode(this.label);
  final String label;

  static ReaderWritingMode fromCode(Object? code) =>
      values.firstWhere((mode) => mode.name == code, orElse: () => book);
}

/// 参数取值范围与默认值（设计文档 9.3 Token 表）。
abstract final class ReadingLimits {
  static const int minFontSize = 14;
  static const int maxFontSize = 44;
  static const double minLineHeight = 1.1;
  static const double maxLineHeight = 3.5;
  static const int maxParagraphGapPx = 75;

  static const double minHorizontalPadding = 0;
  static const double maxHorizontalPadding = 40;

  static const int defaultFontSize = 17;
  static const double defaultLineHeight = 1.7;
  static const double defaultParagraphGapEm = 0.6;
  static const double defaultHorizontalPadding = 24;

  /// 正文上下留白（不含安全区与底部信息行）
  static const double verticalPadding = 24;

  // 段距按像素调节、按 em 存储。按实际字号换算上限，读回和修改时用同一规则。
  static double clampParagraphGapEm(double em, int fontSize) {
    final size = fontSize.clamp(minFontSize, maxFontSize);
    return em.clamp(0.0, maxParagraphGapPx / size);
  }
}

/// 内置默认阅读设置（设计文档 9.3 Token 表）。
///
/// 简化排版默认使用系统字体；原书排版默认保留原书字体。
/// 库里存了全局默认值或单书覆盖时，以库里那份为准。
const ReadingSettings kBuiltinReadingSettings = ReadingSettings(
  fontFamily: 'sans-serif',
);

// 旧版本只保存 bold；缺少单书字段仍表示跟随全局，不能误写成 400。
int? _readFontWeight(Map<String, Object?> json) {
  final weight = json['fontWeight'];
  // 试用版保存的半粗 600 恢复为 500，仍保留原来的半粗选择。
  if (weight == 600) return 500;
  if (weight == 400 || weight == 500 || weight == 700) {
    return (weight as num).toInt();
  }
  final oldBold = json['bold'];
  return oldBold is bool ? (oldBold ? 700 : 400) : null;
}

class ReadingSettings {
  const ReadingSettings({
    this.fontSize = ReadingLimits.defaultFontSize,
    this.lineHeight = ReadingLimits.defaultLineHeight,
    this.paragraphGapEm = ReadingLimits.defaultParagraphGapEm,
    this.horizontalPadding = ReadingLimits.defaultHorizontalPadding,
    this._pageMargins,
    this.indent = true,
    this.fontFamily,
    this.fontOnlyInReader = true,
    this.fontWeight = 400,
    this.useOriginalFont = true,
    this.useBookFontsInSimplified = false,
    this.layoutMode = ReadingLayoutMode.simplified,
    this.writingMode = ReaderWritingMode.book,
    this.pdfLayoutMode = ReadingLayoutMode.original,
    this.pageTurnEffect = PageTurnEffect.curl,
    this.pdfPageTurnEffect = PageTurnEffect.curl,
    this.autoScrollSpeed = 24,
    this.autoScanSeconds = 8,
    this.bookEdges = false,
    this.landscape = false,
    this.landscapeSpread = false,
    this.autoKeepAwake = true,
  });

  /// 正文字号 14–44
  final int fontSize;

  /// 行高倍数 1.1–3.5
  final double lineHeight;

  /// 段后间距，相对字号（em）
  final double paragraphGapEm;

  /// 正文左右页边距
  final double horizontalPadding;
  final ReaderPageMargins? _pageMargins;
  ReaderPageMargins get pageMargins =>
      _pageMargins ?? readReaderMargins(null, horizontalPadding);

  /// 普通正文首行缩进 2em
  final bool indent;

  /// 字体标识；null 表示系统默认字体。
  /// 后续打包字体时换成「字体文件名 + 哈希」，进缓存键。
  final String? fontFamily;

  /// 全局字体的应用范围；单书覆盖不能改变应用界面的字体。
  final bool fontOnlyInReader;

  /// 正文字重：正常 400、半粗 500、粗体 700；原书字体另行保存。
  final int fontWeight;
  final bool useOriginalFont;
  // 旧原书排版默认开启原书字体。简化排版必须单独记录用户的主动选择。
  final bool useBookFontsInSimplified;

  bool usesBookFont(ReadingLayoutMode mode) =>
      mode.isOriginal ? useOriginalFont : useBookFontsInSimplified;

  ReadingSettings withFontChoice(String id, ReadingLayoutMode mode) {
    if (id == '__original') {
      return mode.isOriginal
          ? copyWith(useOriginalFont: true)
          : copyWith(useBookFontsInSimplified: true);
    }
    return copyWith(
      fontFamily: id,
      useOriginalFont: false,
      useBookFontsInSimplified: false,
    );
  }

  /// EPUB／MOBI／AZW3 的排版模式。
  final ReadingLayoutMode layoutMode;
  final ReaderWritingMode writingMode;

  /// PDF 独立保存模式。旧设置没有这一项时默认显示原页。
  final ReadingLayoutMode pdfLayoutMode;

  /// TXT 始终按简化排版显示，兼容版为 EPUB 保存的原书模式也不影响它。
  ReadingLayoutMode layoutModeForBook(BookFormat? format) => switch (format) {
    BookFormat.txt ||
    BookFormat.cbz ||
    BookFormat.zip => ReadingLayoutMode.simplified,
    BookFormat.pdf => pdfLayoutMode,
    _ => layoutMode.forBuild(pdf: false),
  };

  final PageTurnEffect pageTurnEffect;

  /// PDF 原页的选择，自由视图和固定视图共用；电子书模式使用 pageTurnEffect。
  final PageTurnEffect pdfPageTurnEffect;

  /// 滚动速度用逻辑像素/秒；扫描耗时单独保存，互不换算。
  final double autoScrollSpeed;
  final int autoScanSeconds;
  final bool bookEdges;
  final bool landscape;
  final bool landscapeSpread;
  final bool autoKeepAwake;

  /// 双页偏好始终可设置，仅横屏阅读时启用。PDF原页由界面设置层排除。
  bool get spreadEnabled => landscape && landscapeSpread;

  /// 段后间距的像素值
  double get paragraphGap => paragraphGapEm * fontSize;

  /// 字号与段距分别调整；仍用原来的 em 字段保存，兼容已有数据。
  ReadingSettings withFontSize(int size) {
    final next = size.clamp(
      ReadingLimits.minFontSize,
      ReadingLimits.maxFontSize,
    );
    return copyWith(fontSize: next, paragraphGapEm: paragraphGap / next);
  }

  ReadingSettings copyWith({
    int? fontSize,
    double? lineHeight,
    double? paragraphGapEm,
    double? horizontalPadding,
    ReaderPageMargins? pageMargins,
    bool? indent,
    String? fontFamily,
    bool? fontOnlyInReader,
    int? fontWeight,
    bool? useOriginalFont,
    bool? useBookFontsInSimplified,
    bool clearFontFamily = false,
    ReadingLayoutMode? layoutMode,
    ReaderWritingMode? writingMode,
    ReadingLayoutMode? pdfLayoutMode,
    PageTurnEffect? pageTurnEffect,
    PageTurnEffect? pdfPageTurnEffect,
    double? autoScrollSpeed,
    int? autoScanSeconds,
    bool? bookEdges,
    bool? landscape,
    bool? landscapeSpread,
    bool? autoKeepAwake,
  }) => ReadingSettings(
    fontSize: (fontSize ?? this.fontSize).clamp(
      ReadingLimits.minFontSize,
      ReadingLimits.maxFontSize,
    ),
    lineHeight: (lineHeight ?? this.lineHeight).clamp(
      ReadingLimits.minLineHeight,
      ReadingLimits.maxLineHeight,
    ),
    paragraphGapEm: ReadingLimits.clampParagraphGapEm(
      paragraphGapEm ?? this.paragraphGapEm,
      fontSize ?? this.fontSize,
    ),
    pageMargins: pageMargins ?? _pageMargins,
    horizontalPadding: (horizontalPadding ?? this.horizontalPadding).clamp(
      ReadingLimits.minHorizontalPadding,
      ReadingLimits.maxHorizontalPadding,
    ),
    indent: indent ?? this.indent,
    fontWeight: fontWeight ?? this.fontWeight,
    useOriginalFont: useOriginalFont ?? this.useOriginalFont,
    useBookFontsInSimplified:
        useBookFontsInSimplified ?? this.useBookFontsInSimplified,
    fontOnlyInReader: fontOnlyInReader ?? this.fontOnlyInReader,
    fontFamily: clearFontFamily ? null : (fontFamily ?? this.fontFamily),
    layoutMode: layoutMode ?? this.layoutMode,
    writingMode: writingMode ?? this.writingMode,
    pdfLayoutMode: pdfLayoutMode ?? this.pdfLayoutMode,
    pageTurnEffect: pageTurnEffect ?? this.pageTurnEffect,
    pdfPageTurnEffect: pdfPageTurnEffect ?? this.pdfPageTurnEffect,
    autoScrollSpeed: (autoScrollSpeed ?? this.autoScrollSpeed).clamp(12, 80),
    autoScanSeconds: (autoScanSeconds ?? this.autoScanSeconds).clamp(2, 30),
    bookEdges: bookEdges ?? this.bookEdges,
    landscape: landscape ?? this.landscape,
    landscapeSpread: landscapeSpread ?? this.landscapeSpread,
    autoKeepAwake: autoKeepAwake ?? this.autoKeepAwake,
  );

  /// 「单书覆盖 > 全局设置 > 内置默认」的字段级合并（设计文档 2.3）。
  ///
  /// [overrides] 里为 null 的项表示未覆盖，沿用下层值。
  ReadingSettings mergeOver(ReadingSettingsOverrides overrides) =>
      ReadingSettings(
        fontSize: overrides.fontSize ?? fontSize,
        lineHeight: overrides.lineHeight ?? lineHeight,
        paragraphGapEm: overrides.paragraphGapEm ?? paragraphGapEm,
        pageMargins:
            overrides.pageMargins ??
            (overrides.horizontalPadding == null
                ? pageMargins
                : readReaderMargins(null, overrides.horizontalPadding!)),
        horizontalPadding: overrides.horizontalPadding ?? horizontalPadding,
        indent: overrides.indent ?? indent,
        fontWeight: overrides.fontWeight ?? fontWeight,
        useOriginalFont: overrides.useOriginalFont ?? useOriginalFont,
        useBookFontsInSimplified: useBookFontsInSimplified,
        fontFamily: overrides.fontFamily ?? fontFamily,
        fontOnlyInReader: fontOnlyInReader,
        layoutMode: overrides.layoutMode ?? layoutMode,
        writingMode: overrides.writingMode ?? writingMode,
        pdfLayoutMode: pdfLayoutMode,
        pageTurnEffect: overrides.pageTurnEffect ?? pageTurnEffect,
        pdfPageTurnEffect: pdfPageTurnEffect,
        autoScrollSpeed: overrides.autoScrollSpeed ?? autoScrollSpeed,
        autoScanSeconds: overrides.autoScanSeconds ?? autoScanSeconds,
        bookEdges: overrides.bookEdges ?? bookEdges,
        landscape: overrides.landscape ?? landscape,
        landscapeSpread: overrides.landscapeSpread ?? landscapeSpread,
        autoKeepAwake: overrides.autoKeepAwake ?? autoKeepAwake,
      );

  Map<String, Object?> toJson() => {
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'paragraphGapEm': paragraphGapEm,
    'horizontalPadding': horizontalPadding,
    'pageMargins': pageMargins.toJson(),
    'indent': indent,
    'fontWeight': fontWeight,
    'useOriginalFont': useOriginalFont,
    if (useBookFontsInSimplified) 'useBookFontsInSimplified': true,
    'fontOnlyInReader': fontOnlyInReader,
    if (fontFamily != null) 'fontFamily': fontFamily,
    // 老数据没有这一项：读出来就是默认的简化排版（加键不迁移 schema）
    'layoutMode': layoutMode.code,
    if (writingMode != ReaderWritingMode.book) 'writingMode': writingMode.name,
    'pdfLayoutMode': pdfLayoutMode.code,
    'pageTurnEffect': pageTurnEffect.name,
    'pdfPageTurnEffect': pdfPageTurnEffect.name,
    'autoScrollSpeed': autoScrollSpeed,
    'autoScanSeconds': autoScanSeconds,
    'bookEdges': bookEdges,
    'landscape': landscape,
    'landscapeSpread': landscapeSpread,
    'autoKeepAwake': autoKeepAwake,
  };

  /// 解码设置：单项越界或类型不对只回退该项，不影响其它项
  /// （设计文档 7.2 实现约定）。
  static ReadingSettings fromJson(Map<String, Object?> json) {
    const base = ReadingSettings();
    final size = (json['fontSize'] as num?)?.toInt();
    final line = (json['lineHeight'] as num?)?.toDouble();
    final gap = (json['paragraphGapEm'] as num?)?.toDouble();
    final padding = (json['horizontalPadding'] as num?)?.toDouble();
    final indent = json['indent'];
    final family = json['fontFamily'];
    final turn = PageTurnEffect.fromCode(json['pageTurnEffect']);
    return ReadingSettings(
      fontSize: size == null
          ? base.fontSize
          : size.clamp(ReadingLimits.minFontSize, ReadingLimits.maxFontSize),
      lineHeight: line == null
          ? base.lineHeight
          : line.clamp(
              ReadingLimits.minLineHeight,
              ReadingLimits.maxLineHeight,
            ),
      paragraphGapEm: gap == null
          ? base.paragraphGapEm
          : ReadingLimits.clampParagraphGapEm(gap, size ?? base.fontSize),
      pageMargins: json['pageMargins'] == null
          ? null
          : readReaderMargins(
              json['pageMargins'],
              padding ?? base.horizontalPadding,
            ),
      horizontalPadding: padding == null
          ? base.horizontalPadding
          : padding.clamp(
              ReadingLimits.minHorizontalPadding,
              ReadingLimits.maxHorizontalPadding,
            ),
      indent: indent is bool ? indent : base.indent,
      fontWeight: _readFontWeight(json) ?? 400,
      useOriginalFont: json['useOriginalFont'] is bool
          ? json['useOriginalFont'] as bool
          : true,
      useBookFontsInSimplified: json['useBookFontsInSimplified'] == true,
      fontOnlyInReader: json['fontOnlyInReader'] as bool? ?? true,
      fontFamily: family is String && family.isNotEmpty ? family : null,
      layoutMode: ReadingLayoutMode.fromCode(json['layoutMode']),
      writingMode: ReaderWritingMode.fromCode(json['writingMode']),
      pdfLayoutMode: ReadingLayoutMode.fromCode(
        json['pdfLayoutMode'],
        fallback: base.pdfLayoutMode,
      ),
      pageTurnEffect: turn,
      // 兼容旧设置和备份。下次保存时两项同时落库，之后可独立修改。
      pdfPageTurnEffect: PageTurnEffect.fromCode(
        json['pdfPageTurnEffect'],
        fallback: turn,
      ),
      autoScrollSpeed:
          (json['autoScrollSpeed'] as num?)?.toDouble().clamp(12, 80) ?? 24,
      autoScanSeconds:
          (json['autoScanSeconds'] as num?)?.toInt().clamp(2, 30) ?? 8,
      bookEdges: json['bookEdges'] as bool? ?? false,
      landscape: json['landscape'] as bool? ?? false,
      landscapeSpread: json['landscapeSpread'] as bool? ?? false,
      autoKeepAwake: json['autoKeepAwake'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReadingSettings &&
      other.fontSize == fontSize &&
      other.lineHeight == lineHeight &&
      other.paragraphGapEm == paragraphGapEm &&
      other.horizontalPadding == horizontalPadding &&
      other.pageMargins == pageMargins &&
      other.indent == indent &&
      other.fontWeight == fontWeight &&
      other.useOriginalFont == useOriginalFont &&
      other.useBookFontsInSimplified == useBookFontsInSimplified &&
      other.fontFamily == fontFamily &&
      other.fontOnlyInReader == fontOnlyInReader &&
      other.layoutMode == layoutMode &&
      other.writingMode == writingMode &&
      other.pdfLayoutMode == pdfLayoutMode &&
      other.pageTurnEffect == pageTurnEffect &&
      other.pdfPageTurnEffect == pdfPageTurnEffect &&
      other.autoScrollSpeed == autoScrollSpeed &&
      other.autoScanSeconds == autoScanSeconds &&
      other.bookEdges == bookEdges &&
      other.landscape == landscape &&
      other.landscapeSpread == landscapeSpread &&
      other.autoKeepAwake == autoKeepAwake;

  @override
  int get hashCode => Object.hash(
    fontSize,
    lineHeight,
    paragraphGapEm,
    Object.hash(horizontalPadding, pageMargins),
    indent,
    fontWeight,
    useOriginalFont,
    useBookFontsInSimplified,
    fontFamily,
    fontOnlyInReader,
    (layoutMode, writingMode),
    pdfLayoutMode,
    pageTurnEffect,
    pdfPageTurnEffect,
    bookEdges,
    landscape,
    landscapeSpread,
    autoScrollSpeed,
    autoScanSeconds,
    autoKeepAwake,
  );
}

/// 单书覆盖项：字段为 null 表示这一项沿用全局值。
class ReadingSettingsOverrides {
  const ReadingSettingsOverrides({
    this.fontSize,
    this.lineHeight,
    this.paragraphGapEm,
    this.horizontalPadding,
    this.pageMargins,
    this.indent,
    this.fontFamily,
    this.fontWeight,
    this.useOriginalFont,
    this.layoutMode,
    this.writingMode,
    this.pageTurnEffect,
    this.autoScrollSpeed,
    this.autoScanSeconds,
    this.bookEdges,
    this.landscape,
    this.landscapeSpread,
    this.autoKeepAwake,
  });

  final int? fontSize;
  final double? lineHeight;
  final double? paragraphGapEm;
  final double? horizontalPadding;
  final ReaderPageMargins? pageMargins;
  final bool? indent;
  final String? fontFamily;
  final int? fontWeight;
  final bool? useOriginalFont;

  /// 排版模式覆盖；null 表示跟随全局默认
  final ReadingLayoutMode? layoutMode;
  final ReaderWritingMode? writingMode;
  final PageTurnEffect? pageTurnEffect;
  final double? autoScrollSpeed;
  final int? autoScanSeconds;
  final bool? bookEdges;
  final bool? landscape;
  final bool? landscapeSpread;
  final bool? autoKeepAwake;

  /// 只改传入的那几项，其余保持原样（面板每次只调一个参数）
  ReadingSettingsOverrides copyWith({
    int? fontSize,
    double? lineHeight,
    double? paragraphGapEm,
    double? horizontalPadding,
    ReaderPageMargins? pageMargins,
    bool? indent,
    String? fontFamily,
    int? fontWeight,
    bool? useOriginalFont,
    bool clearFontFamily = false,
    ReadingLayoutMode? layoutMode,
    ReaderWritingMode? writingMode,
    PageTurnEffect? pageTurnEffect,
    double? autoScrollSpeed,
    int? autoScanSeconds,
    bool? bookEdges,
    bool? landscape,
    bool? landscapeSpread,
    bool? autoKeepAwake,
  }) => ReadingSettingsOverrides(
    fontSize: fontSize ?? this.fontSize,
    lineHeight: lineHeight ?? this.lineHeight,
    paragraphGapEm: paragraphGapEm ?? this.paragraphGapEm,
    horizontalPadding: horizontalPadding ?? this.horizontalPadding,
    pageMargins: pageMargins ?? this.pageMargins,
    indent: indent ?? this.indent,
    fontWeight: fontWeight ?? this.fontWeight,
    useOriginalFont: useOriginalFont ?? this.useOriginalFont,
    fontFamily: clearFontFamily ? null : (fontFamily ?? this.fontFamily),
    layoutMode: layoutMode ?? this.layoutMode,
    writingMode: writingMode ?? this.writingMode,
    pageTurnEffect: pageTurnEffect ?? this.pageTurnEffect,
    autoScrollSpeed: autoScrollSpeed ?? this.autoScrollSpeed,
    autoScanSeconds: autoScanSeconds ?? this.autoScanSeconds,
    bookEdges: bookEdges ?? this.bookEdges,
    landscape: landscape ?? this.landscape,
    landscapeSpread: landscapeSpread ?? this.landscapeSpread,
    autoKeepAwake: autoKeepAwake ?? this.autoKeepAwake,
  );

  Map<String, Object?> toJson() => {
    if (fontSize != null) 'fontSize': fontSize,
    if (lineHeight != null) 'lineHeight': lineHeight,
    if (paragraphGapEm != null) 'paragraphGapEm': paragraphGapEm,
    if (horizontalPadding != null) 'horizontalPadding': horizontalPadding,
    if (pageMargins != null) 'pageMargins': pageMargins!.toJson(),
    if (indent != null) 'indent': indent,
    if (fontWeight != null) 'fontWeight': fontWeight,
    if (useOriginalFont != null) 'useOriginalFont': useOriginalFont,
    if (fontFamily != null) 'fontFamily': fontFamily,
    if (layoutMode != null) 'layoutMode': layoutMode!.code,
    if (writingMode != null) 'writingMode': writingMode!.name,
    if (pageTurnEffect != null) 'pageTurnEffect': pageTurnEffect!.name,
    if (autoScrollSpeed != null) 'autoScrollSpeed': autoScrollSpeed,
    if (autoScanSeconds != null) 'autoScanSeconds': autoScanSeconds,
    if (bookEdges != null) 'bookEdges': bookEdges,
    if (landscape != null) 'landscape': landscape,
    if (landscapeSpread != null) 'landscapeSpread': landscapeSpread,
    if (autoKeepAwake != null) 'autoKeepAwake': autoKeepAwake,
  };

  static ReadingSettingsOverrides fromJson(Map<String, Object?> json) =>
      ReadingSettingsOverrides(
        fontSize: (json['fontSize'] as num?)?.toInt(),
        lineHeight: (json['lineHeight'] as num?)?.toDouble(),
        paragraphGapEm: (json['paragraphGapEm'] as num?)?.toDouble(),
        pageMargins: json['pageMargins'] == null
            ? null
            : readReaderMargins(
                json['pageMargins'],
                (json['horizontalPadding'] as num?)?.toDouble() ?? 24,
              ),
        horizontalPadding: (json['horizontalPadding'] as num?)?.toDouble(),
        indent: json['indent'] is bool ? json['indent'] as bool : null,
        fontWeight: _readFontWeight(json),
        useOriginalFont: json['useOriginalFont'] is bool
            ? json['useOriginalFont'] as bool
            : null,
        fontFamily: json['fontFamily'] is String
            ? json['fontFamily'] as String
            : null,
        // 键不存在时是 null（未覆盖），不能用 fromCode 的默认值兜底
        pageTurnEffect: json.containsKey('pageTurnEffect')
            ? PageTurnEffect.fromCode(json['pageTurnEffect'])
            : null,
        autoScrollSpeed: (json['autoScrollSpeed'] as num?)?.toDouble().clamp(
          12,
          80,
        ),
        autoScanSeconds: (json['autoScanSeconds'] as num?)?.toInt().clamp(
          2,
          30,
        ),
        bookEdges: json['bookEdges'] as bool?,
        landscape: json['landscape'] as bool?,
        landscapeSpread: json['landscapeSpread'] as bool?,
        autoKeepAwake: json['autoKeepAwake'] as bool?,
        layoutMode: json.containsKey('layoutMode')
            ? ReadingLayoutMode.fromCode(json['layoutMode'])
            : null,
        writingMode: json.containsKey('writingMode')
            ? ReaderWritingMode.fromCode(json['writingMode'])
            : null,
      );

  bool get isEmpty =>
      fontSize == null &&
      lineHeight == null &&
      paragraphGapEm == null &&
      horizontalPadding == null &&
      pageMargins == null &&
      indent == null &&
      fontWeight == null &&
      useOriginalFont == null &&
      fontFamily == null &&
      layoutMode == null &&
      writingMode == null &&
      pageTurnEffect == null &&
      autoScrollSpeed == null &&
      autoScanSeconds == null &&
      bookEdges == null &&
      landscape == null &&
      landscapeSpread == null &&
      autoKeepAwake == null;

  /// 把当前设置整体变成一份覆盖（「恢复全局」是删除覆盖，不是写全局快照）。
  static ReadingSettingsOverrides of(ReadingSettings settings) =>
      ReadingSettingsOverrides(
        fontSize: settings.fontSize,
        lineHeight: settings.lineHeight,
        paragraphGapEm: settings.paragraphGapEm,
        horizontalPadding: settings.horizontalPadding,
        pageMargins: settings.pageMargins,
        indent: settings.indent,
        fontWeight: settings.fontWeight,
        useOriginalFont: settings.useOriginalFont,
        fontFamily: settings.fontFamily,
        layoutMode: settings.layoutMode,
        writingMode: settings.writingMode,
        pageTurnEffect: settings.pageTurnEffect,
        autoScrollSpeed: settings.autoScrollSpeed,
        autoScanSeconds: settings.autoScanSeconds,
        bookEdges: settings.bookEdges,
        landscape: settings.landscape,
        landscapeSpread: settings.landscapeSpread,
        autoKeepAwake: settings.autoKeepAwake,
      );
}

/// 全局阅读偏好（设计文档 2.3 的「全局阅读默认值」层）。
///
/// 启动时由 `bootstrap` 读一次注入，让阅读页第一帧就是用户上次的主题与排版，
/// 不会先按内置默认值画一遍再切（AGENTS 规则 8）。
class GlobalReadingPreferences {
  const GlobalReadingPreferences({
    this.typography = kBuiltinReadingSettings,
    this.themeId,
    this.customThemes = const [],
  });

  final List<CustomReadingTheme> customThemes;

  /// 库里没有任何设置时使用（内置默认值）
  static const defaults = GlobalReadingPreferences();

  final ReadingSettings typography;

  /// 阅读主题标识（`ReadingTheme.name`）；null 表示用内置默认主题
  final String? themeId;

  @override
  bool operator ==(Object other) =>
      other is GlobalReadingPreferences &&
      other.typography == typography &&
      other.themeId == themeId &&
      other.customThemes == customThemes;

  @override
  int get hashCode => Object.hash(typography, themeId, customThemes);
}
