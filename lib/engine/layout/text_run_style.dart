part of 'block_measure.dart';

extension _TextRunStyles on BlockMeasurer {
  TextStyle _textRunStyle(
    ContentBlock block,
    ResolvedBlockStyle style,
    TextRun run, {
    int? styleLevel,
    bool useAuthorHeight = false,
    List<Shadow>? textShadow,
  }) {
    List<String>? fontFamilies(TextRun run) =>
        !options.settings.useBookFontsInSimplified
        ? null
        : styleTable?[run.styleId ?? 0].text.fontFamilies ??
              style.computed.text.fontFamilies;
    final language =
        styleTable?[run.styleId ?? 0].text.language ??
        style.computed.text.language;
    final runWeight = styleTable?[run.styleId ?? 0].text.fontWeight?.value;
    // 空值表示书内未声明字重，标题才使用阅读器默认的加粗档。
    final headingUsesBodyWeight =
        block.kind == BlockKind.heading &&
        !run.bold &&
        (runWeight ?? style.computed.text.fontWeight?.value) == 400;
    final headingEmphasis = block.kind != BlockKind.heading || !run.bold
        ? null
        : runWeight == null ||
              runWeight > (style.computed.text.fontWeight?.value ?? 400)
        ? runWeight ?? 600
        : null;
    return _styles.putIfAbsent(
      (
        style.computed.text,
        language,
        flatNest || useAuthorHeight
            ? (styleTable?[run.styleId ?? 0].text.lineHeight)
            : null,
        fontFamilies(run),
        block.kind,
        styleLevel ?? block.level,
        run.bold,
        run.italic,
        headingEmphasis,
        headingUsesBodyWeight,
        run.isScript ? (run.superscript ? 1 : 2) : 0,
        run.color ?? 0,
        styleTable?[run.styleId ?? 0].text.decoration,
        run.sizeScale,
        _runStyleOf(run).hasFontSize,
        textShadow == null ? 0 : 1,
        // 0 无、1 下划线、2 删除线、3 两者都有
        (run.underline ? 1 : 0) | (run.strike ? 2 : 0),
      ),
      () => _specifiedLineHeight(
        options.publicationFonts
            .apply(
              options.textStyleFor(
                block.kind,
                level: styleLevel ?? block.level,
                bold: run.bold,
                italic: run.italic,
                headingEmphasis: headingEmphasis,
                headingUsesBodyWeight: headingUsesBodyWeight,
                script: run.isScript ? (run.superscript ? 1 : 2) : 0,
                color: run.color == null ? null : Color(run.color!),
                sizeScale: run.sizeScale,
                hasFontSize: _runStyleOf(run).hasFontSize,
                shadows: textShadow,
                underline: run.underline,
                strike: run.strike,
                bookDecoration: styleTable?[run.styleId ?? 0].text.decoration,
                letterSpacing: style.letterSpacing,
                wordSpacing: style.wordSpacing,
              ),
              fontFamilies(run),
            )
            .copyWith(locale: bookLocale(language)),
        styleTable?[run.styleId ?? 0].text.lineHeight,
        useAuthorHeight: flatNest || useAuthorHeight,
      ),
    );
  }
}
