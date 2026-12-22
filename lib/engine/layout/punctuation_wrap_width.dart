part of 'block_measure.dart';

// 断行仍由 TextPainter 决定。只检查中文正文自动折行时，常见的
// 「字＋闭标点」和「开标点＋字」是否把原本放得下的内容一起带走。
const _cjkLetter =
    r'[\u3041-\u3096\u30a1-\u30fa\u3400-\u9fff\uf900-\ufaff'
    r'\uac00-\ud7a3\u{20000}-\u{323af}][\ufe00-\ufe0f\u{e0100}-\u{e01ef}]?';
const _punctuationNeighbor = '$_cjkLetter|[a-zA-Z0-9]+';
final _punctuationGroup = RegExp(
  '($_punctuationNeighbor)([${TextFlowRules.closing}]+)|'
  '([${TextFlowRules.opening}]+)($_punctuationNeighbor)([${TextFlowRules.closing}]*)',
  unicode: true,
);

bool _asciiWordUnit(int unit) =>
    (unit >= 48 && unit <= 57) ||
    (unit >= 65 && unit <= 90) ||
    (unit >= 97 && unit <= 122);

extension _PunctuationWrapWidth on BlockMeasurer {
  // 横排正文的普通折行与避头尾行共用栏宽。仍保留原书的左右对齐，
  // 使末行、手动换行和单行署名按原位置绘制。表格仍遵守格内对齐。
  bool _fillAlignedParagraph(BlockKind kind, String? align) =>
      kind == BlockKind.paragraph &&
      (align == 'left' || align == 'right') &&
      !flatNest &&
      !authorTableCell &&
      !tableBody;

  /// 确认避头尾挪走了原本放得下的内容后，返回本行的可用宽度。
  /// 英文词或数字与标点相邻时按整词检查，保留正常的词间换行。
  double? _punctuationWrapWidth({
    required String text,
    required List<TextRun> runs,
    required List<TextStyle> styles,
    required int from,
    required int end,
    required int limit,
    required int prefixLength,
    required double naturalWidth,
    required double available,
    required bool rtl,
  }) {
    if (end >= limit ||
        end <= math.max(from, prefixLength) ||
        naturalWidth >= available - .01) {
      return null;
    }
    // 特长英文词可能被原排版硬拆成多行，词内断点不会触发标点补偿。
    if (_asciiWordUnit(text.codeUnitAt(end - 1)) &&
        _asciiWordUnit(text.codeUnitAt(end))) {
      return null;
    }
    final group = _punctuationGroup.matchAsPrefix(text, end);
    if (group == null || group.end > limit) return null;

    final atoms = group[1] == null
        ? group[3]!.characters
              .followedBy([group[4]!])
              .followedBy(group[5]!.characters)
        : [group[1]!].followedBy(group[2]!.characters);
    var fittingWidth = naturalWidth, stop = end;
    for (final atom in atoms) {
      stop += atom.length;
      final probe = TextPainter(
        text: TextSpan(
          children: BlockMeasurer._slice(
            runs,
            styles,
            from,
            stop,
            fixedPrefixLength: prefixLength,
          ),
        ),
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        textScaler: options.textScaler,
      )..layout();
      final width = probe.computeLineMetrics().single.width;
      probe.dispose();
      if (width > available + .0001) {
        return fittingWidth > naturalWidth + .01 ? available : null;
      }
      fittingWidth = width;
    }
    // 整组都能放下时，这个断点来自别的约束，保留原来的行宽。
    return null;
  }
}
