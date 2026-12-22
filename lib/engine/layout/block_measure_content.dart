part of 'block_measure.dart';

extension _BlockContent on BlockMeasurer {
  FutureOr<MeasuredBlock> _measure(
    ContentBlock block, {
    ({bool Function() due, Future<void> Function() pause})? breaks,
    required bool withIndent,
    required bool asChapterTitle,
    required int sourceOffset,
  }) {
    switch (block.kind) {
      case BlockKind.image:
        return _measureImage(block);
      case BlockKind.divider:
        return _measureDivider(block);
      case BlockKind.heading:
      case BlockKind.paragraph:
      case BlockKind.listItem:
      case BlockKind.quote:
      case BlockKind.codeBlock:
      case BlockKind.caption:
      case BlockKind.footnote:
        if (!asChapterTitle) {
          return _textResult(
            block,
            breaks: breaks,
            withIndent: withIndent,
            sourceOffset: sourceOffset,
          );
        }
        final measured = _measureText(block, withIndent: false, styleLevel: 0);
        return MeasuredBlock(
          blockId: measured.blockId,
          kind: measured.kind,
          level: measured.level,
          text: measured.text,
          runs: measured.runs,
          runStyles: measured.runStyles,
          lines: measured.lines,
          // 章题整体高度：文字 + 间隔 + 短分隔线
          height: measured.height + kTitleRuleGap + kTitleRuleThickness,
          inset: measured.inset,
          layoutWidth: measured.layoutWidth,
          isTitleDecoration: true,
          // 书内的对齐、列表标记、上下标等显示属性同样要带过来
          align: measured.align,
          justify: measured.justify,
          marker: measured.marker,
          markerInset: measured.markerInset,
          hasScript: measured.hasScript,
          displayPrefixLength: measured.displayPrefixLength,
          // 书内样式表给的盒子（彩色章题横幅）也要保留
          box: measured.box,
          boxId: measured.boxId,
          boxIndent: measured.boxIndent,
          bodyTop: measured.bodyTop,
          bodyBottom: measured.bodyBottom,
          textStyle: measured.textStyle,
          inlineImages: measured.inlineImages,
          inlineBoxes: measured.inlineBoxes,
        );
    }
  }
}

// 迭代器只在需要暂停时给出 null，末项是完整的段落。中途取消时不会执行保存。
Future<MeasuredBlock> _continueInline(
  Iterator<MeasuredBlock?> it,
  Future<void> Function() pause,
  MeasuredBlock Function(MeasuredBlock) finish,
) async {
  do {
    await pause();
    it.moveNext();
  } while (it.current == null);
  return finish(it.current!);
}
