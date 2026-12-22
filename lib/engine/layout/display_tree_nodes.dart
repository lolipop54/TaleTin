part of 'display_tree.dart';

bool _paintedSide(BorderSideSpec? side) =>
    side != null &&
    side.isVisible &&
    (side.color?.argb ?? 0xff000000) >>> 24 != 0;

bool _onlyDecoratedText(
  ContentBlock block,
  StyleTable table,
  Set<int> hidden,
  List<(int, int)>? hiddenText,
) {
  final ranges = <(int, int)>[];
  for (final span in block.inlineBoxes) {
    if (hidden.contains(span.id) || span.start == span.end) continue;
    final box = table[span.styleId ?? 0].box;
    final border = box.border;
    if ((box.background?.color?.argb ?? 0) >>> 24 != 0 ||
        box.background?.imageUrl != null ||
        (border != null &&
            [
              border.top,
              border.right,
              border.bottom,
              border.left,
            ].any(_paintedSide))) {
      ranges.add((span.start, span.end));
    }
  }
  if (ranges.isEmpty) return false;
  // 嵌套和相邻的装饰可以合成一个角标；空白和隐藏文字不打断它。
  // 只要还有可见正文未被覆盖，整段继续使用阅读器行距。
  if (hiddenText != null) ranges.addAll(hiddenText);
  ranges.sort((a, b) => a.$1.compareTo(b.$1));
  String? text;
  bool hasText(int from, int to) =>
      from < to &&
      (text ??= block.runs.map((r) => r.text).join())
          .substring(from, to)
          .trim()
          .isNotEmpty;
  var end = 0;
  for (final range in ranges) {
    if (hasText(end, range.$1)) return false;
    if (range.$2 > end) end = range.$2;
  }
  return !hasText(end, block.runLength);
}

class DisplayContainer {
  const DisplayContainer({
    required this.elementId,
    required this.styleId,
    required this.first,
    required this.last,
    required this.role,
    required this.tag,
  });

  final int elementId;
  final int styleId;

  /// 这个块是不是该容器在本章的第一块／最后一块：只有首尾块计上下内边距和边框。
  final bool first;
  final bool last;
  final String role;
  final String tag;

  /// 保留真实标签：blockquote 与 div 的来源角色同为 block，不能靠角色辨别缩进。
  bool get isQuoteOrList =>
      const {'blockquote', 'ul', 'ol', 'dl'}.contains(tag);
}

/// 原元素关系与实际显示角色分别保存；正文范围不承担容器身份。
class DisplayNode {
  DisplayNode({
    required this.element,
    required this.display,
    this.anonymous = false,
  });
  final DisplayElement element;
  final DisplaySpec display;
  final bool anonymous;
  DisplayNode? parent;
  final List<DisplayNode> children = [];
  bool get isBlock => isBlockDisplay(display);

  /// 换行和媒体是行流里的事件，不是可拆分文字的容器。它们仍由同一
  /// 显示角色提供边界，不能把换行占位字符单独量成一个“文字段”。
  bool get isTextContainer =>
      isBlock &&
      element.tag != 'br' &&
      element.role != 'image' &&
      element.role != 'divider';
}

extension _TableBreaks on DisplayTree {
  // 横排按视觉顺序从表题或首格进入整表，竖排统一从首格进入。
  // 两个入口共用表前断点，表内仍按行切页，不把表题单独挤到空白页。
  void _shareTableBreaks(List<ContentTable> tables) {
    if (pageBreaks.isEmpty || tables.isEmpty || !authoritative) return;
    for (final node in nodes) {
      if (node.element.role != 'caption' ||
          hiddenElements.contains(node.element.id)) {
        continue;
      }
      final ordinal = node.parent?.element.table;
      if (ordinal == null || ordinal < 0 || ordinal >= tables.length) continue;
      final cells = tables[ordinal].blockIds;
      final first = cells.firstOrNull;
      if (first == null) continue;
      final visible = cells
          .where((id) => !hiddenBlocks.contains(blockIndexById[id]))
          .firstOrNull;
      final caption = blocksOf(node)
          .where((id) => !hiddenBlocks.contains(blockIndexById[id]))
          .firstOrNull;
      if (caption == null || visible == null) continue;
      if (pageBreaks[caption]?.contains(0) == true ||
          pageBreaks[visible]?.contains(0) == true) {
        for (final id in {first, visible, caption}) {
          (pageBreaks[id] ??= {}).add(0);
        }
      }
    }
  }
}
