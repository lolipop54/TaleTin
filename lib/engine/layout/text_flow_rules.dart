import '../../domain/models/book_document.dart';

/// 横排和竖排都遵守的正文规则。测量字形和选择实际断点仍由各自的排版器负责。
abstract final class TextFlowRules {
  // 开标点不落在行尾或列尾，闭标点不单独出现在行首或列首。
  // 横排还会将这两组字符放入正则字符类，勿在这里追加西文方括号。
  static const opening = '（【〔［｛《〈「『〖〘〚“‘';
  static const closing = '，、。！？；：）】〕］｝》〉」』〗〙〛”’．％';

  static bool isProse(BlockKind kind) => switch (kind) {
    BlockKind.paragraph ||
    BlockKind.listItem ||
    BlockKind.quote ||
    BlockKind.footnote => true,
    _ => false,
  };

  /// 只在自动换行或换列时拉开间距。保留书内对齐的横排行也可能因标点提前折行。
  static bool shouldSpace({
    required bool justify,
    required bool hasMore,
    required bool hardBreak,
    bool compensatePunctuation = false,
  }) => !hardBreak && hasMore && (justify || compensatePunctuation);

  /// 字距每增加 1 个逻辑像素，整行或整列实际增长 [gain]。
  /// 横排使用实测增量（可含小数），竖排每个可分配间隙恰好增长 1。
  static double spacing(double remaining, double gain) =>
      remaining > 0 && gain > 0 ? remaining / gain : 0;
}
