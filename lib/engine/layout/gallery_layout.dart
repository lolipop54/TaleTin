import 'dart:math' as math;

import '../../domain/models/book_document.dart';
import '../../domain/models/display_source_index.dart';
import '../parsers/epub/publication_spread_chapters.dart';
import '../styles/computed_style.dart' show SizeStyleSpec;
import '../styles/style_box_value.dart';
import '../styles/style_table.dart';
import '../styles/style_value.dart';
import 'measured_block.dart';
import 'vertical_margins.dart';

/// 同一容器的每个子项都只放一张图时，才按图集处理。正文里的相邻插图、
/// 混排的图文、表格和整页漫画不因相邻而成组。只记原文位置，不缓存像素。
Map<String, String> galleryLeaders(
  DisplaySourceIndex source,
  ChapterContent content,
  Set<int> hidden,
  StyleTable styles,
) {
  if (content.isFixedImagePage || content.blocks.length < 2) return const {};
  final groups = <String, String>{};
  for (final parent in source.elements) {
    final first = parent.firstBlock;
    if (first == null ||
        parent.children.length < 2 ||
        parent.lastBlock != first + parent.children.length - 1 ||
        !const {'div', 'figure', 'section', 'ul', 'ol'}.contains(parent.tag) ||
        content.blocks[first].kind != BlockKind.image) {
      continue;
    }
    // 不跨越独立子图集，也不把附带文字、题注或装饰的容器当成纯图集。
    if (!parent.children.indexed.every((entry) {
      final child = source.element(entry.$2)!;
      final i = first + entry.$1;
      return child.firstBlock == i &&
          child.lastBlock == i &&
          content.blocks[i].kind == BlockKind.image;
    })) {
      continue;
    }
    ContentBlock? leader;
    for (var i = first; i <= parent.lastBlock!; i++) {
      final image = content.blocks[i];
      final style = styles[image.styleId ?? 0];
      if (hidden.contains(i) ||
          image.resourcePath == null ||
          (image.resourceWidth ?? 0) <= 0 ||
          (image.resourceHeight ?? 0) <= 0 ||
          style.size.bleed != null ||
          style.size.objectFit == 'none' ||
          source.chainOfBlock(i).any((e) {
            final block = styles[e.styleId ?? 0].block;
            return e.table != null ||
                block.float != null && block.float != FloatSpec.none ||
                block.position == PositionSpec.absolute ||
                block.position == PositionSpec.fixed;
          })) {
        leader = null;
        continue;
      }
      if (leader == null ||
          leader.resourceWidth! * image.resourceHeight! !=
              image.resourceWidth! * leader.resourceHeight! ||
          !_sameImageSizing(styles[leader.styleId ?? 0].size, style.size)) {
        leader = image;
        continue;
      }
      groups[leader.id] = leader.id;
      groups[image.id] = leader.id;
    }
  }
  return groups;
}

bool _sameImageSizing(SizeStyleSpec a, SizeStyleSpec b) =>
    identical(a, b) ||
    a.width == b.width &&
        a.height == b.height &&
        a.minWidth == b.minWidth &&
        a.maxWidth == b.maxWidth &&
        a.minHeight == b.minHeight &&
        a.maxHeight == b.maxHeight &&
        a.boxSizing == b.boxSizing &&
        a.objectFit == b.objectFit;

/// 优先采用原书的 figure/figcaption；普通段落还需居中题注或重复图文结构。
Map<String, ContentBlock> figureCaptions(
  DisplaySourceIndex source,
  ChapterContent content,
  Set<int> hiddenBlocks,
  StyleTable styles,
) {
  final captions = <String, ContentBlock>{};
  final previousByParent = <int, int>{};
  for (final parent in source.elements) {
    for (var at = 1; at < parent.children.length; at++) {
      final image = source.element(parent.children[at - 1])!;
      final caption = source.element(parent.children[at])!;
      final i = image.firstBlock;
      if (i == null ||
          image.lastBlock != i ||
          content.blocks[i].kind != BlockKind.image ||
          (image.tag != 'img' && source.ownerOfBlock(i)?.tag != 'img') ||
          !const {'p', 'figcaption'}.contains(caption.tag) ||
          caption.firstBlock != i + 1 ||
          caption.lastBlock != i + 1 ||
          hiddenBlocks.contains(i) ||
          hiddenBlocks.contains(i + 1)) {
        continue;
      }
      final label = content.blocks[i + 1];
      if (label.kind != BlockKind.paragraph && label.kind != BlockKind.caption) {
        continue;
      }
      final grouped = parent.children.length == 2;
      final semantic =
          parent.tag == 'figure' ||
          caption.tag == 'figcaption' ||
          label.kind == BlockKind.caption;
      final centered =
          styles[caption.styleId ?? label.styleId ?? 0].block.textAlign ==
          TextAlignSpec.center;
      final containedImage =
          image.tag != 'img' || (grouped && parent.tag == 'div');
      if (semantic ||
          (containedImage &&
              label.runLength > 0 &&
              label.runLength <= 120 &&
              centered)) {
        captions[content.blocks[i].id] = label;
      }
      // 普通左对齐正文只有反复出现在独立图文组内才作图注。
      if (!grouped) continue;
      var group = parent;
      while (group.parent != null) {
        final outer = source.element(group.parent!)!;
        if (outer.children.length != 1) break;
        group = outer;
      }
      final key = group.parent;
      if (key == null) continue;
      if (previousByParent[key] == i - 2) {
        captions[content.blocks[i - 2].id] = content.blocks[i - 1];
        captions[content.blocks[i].id] = label;
      }
      previousByParent[key] = i;
    }
  }
  return captions;
}

/// 整页大图给自己的图注留位。下一张图的负边距不能跨到上一张的图注上。
MeasuredBlock fitGalleryImage(
  MeasuredBlock image,
  MeasuredBlock caption,
  double pageHeight,
  double gap,
) {
  final leading = math.max(0.0, image.leadingMargin.extent);
  final available =
      pageHeight -
      image.bodyTop -
      image.bodyBottom -
      leading -
      math.max(0.0, gap);
  // 超过整页的长图注仍从图片下方开始，其余文字交给普通文字分页。
  final captionHeight = caption.height < available || caption.lines.isEmpty
      ? caption.height
      : caption.bodyTop + caption.lines.first.height;
  final remaining = available - captionHeight;
  final size = image.imageSize!;
  final fitted = remaining > 0 && remaining < size.height
      ? size * (remaining / size.height)
      : size;
  return image.withBoxEdges(
    first: image.boxFirst,
    last: image.boxLast,
    height: fitted.height + image.bodyTop + image.bodyBottom,
    imageSize: fitted,
    flowMargins: BlockMargins(VerticalMargin.of(leading), image.trailingMargin),
  );
}

typedef PortraitEntry = ({
  ContentBlock name,
  ContentBlock portrait,
  ContentBlock bio,
});

/// 同一组兄弟中反复出现的短标题、单幅肖像和介绍。保留三个原文块各自的定位。
Map<String, PortraitEntry> portraitEntries(
  DisplaySourceIndex source,
  ChapterContent content,
  Set<int> hidden,
  StyleTable styles,
) {
  final entries = <String, PortraitEntry>{};
  ({
    int imageIndex,
    int parent,
    int? titleStyle,
    int? bodyStyle,
    PortraitEntry entry,
  })?
  previous;
  final blocks = content.blocks;
  for (var i = 1; i + 1 < blocks.length; i++) {
    final image = blocks[i];
    if (image.kind != BlockKind.image ||
        (image.resourceHeight ?? 0) <= (image.resourceWidth ?? 0)) {
      continue;
    }
    final name = blocks[i - 1], bio = blocks[i + 1];
    if (name.kind != BlockKind.paragraph && name.kind != BlockKind.heading ||
        (bio.kind != BlockKind.paragraph && bio.kind != BlockKind.caption) ||
        name.runLength == 0 ||
        name.runLength > 24 ||
        bio.runLength <= name.runLength ||
        hidden.contains(i - 1) ||
        hidden.contains(i) ||
        hidden.contains(i + 1)) {
      continue;
    }
    final title = source.ownerOfBlock(i - 1), text = source.ownerOfBlock(i + 1);
    final parent = title?.parent;
    if (parent == null || text?.parent != parent) continue;
    var picture = source.ownerOfBlock(i);
    while (picture != null &&
        picture.firstBlock == i &&
        picture.lastBlock == i &&
        picture.parent != parent &&
        picture.parent != null) {
      picture = source.element(picture.parent!);
    }
    if (picture?.parent != parent ||
        picture?.firstBlock != i ||
        picture?.lastBlock != i) {
      continue;
    }
    // 真正左右浮动或绝对定位的肖像由原书的绕排规则处理。
    if (source.chainOfBlock(i).any((e) {
      final style = styles[e.styleId ?? 0].block;
      return style.float == FloatSpec.left ||
          style.float == FloatSpec.right ||
          style.position == PositionSpec.absolute ||
          style.position == PositionSpec.fixed;
    })) {
      continue;
    }
    var groupParent = parent;
    var wrapper = source.element(parent)!;
    if (wrapper.firstBlock == i - 1 && wrapper.lastBlock == i + 1) {
      while (wrapper.parent != null) {
        final outer = source.element(wrapper.parent!)!;
        groupParent = outer.id;
        if (outer.children.length != 1) break;
        wrapper = outer;
      }
    }
    final entry = (name: name, portrait: image, bio: bio);
    if (previous != null &&
        previous.imageIndex == i - 3 &&
        previous.parent == groupParent &&
        previous.titleStyle == title!.styleId &&
        previous.bodyStyle == text!.styleId) {
      for (final group in [previous.entry, entry]) {
        entries[group.name.id] = entries[group.portrait.id] = group;
      }
    }
    previous = (
      imageIndex: i,
      parent: groupParent,
      titleStyle: title!.styleId,
      bodyStyle: text!.styleId,
      entry: entry,
    );
  }
  return entries;
}

/// 只保留介绍开头，长介绍剩下的行仍由分页器自然断开。
double biographyStartHeight(MeasuredBlock bio) => bio.lines.length <= 2
    ? bio.height
    : bio.bodyTop + bio.lines[0].height + bio.lines[1].height;

/// SVG 内嵌位图和普通 img 都以一个图片块进入排版。
String? standaloneCover(ChapterContent chapter, Set<int> hidden) {
  final source = chapter.displaySourceJson;
  final declared = source?['coverPage'] == true;
  final asset = source?['coverImage'];
  if (!declared && asset == null) return null;
  ContentBlock? image;
  for (final (i, block) in chapter.blocks.indexed) {
    if (hidden.contains(i)) continue;
    if (image != null ||
        block.kind != BlockKind.image ||
        (!declared && block.resourcePath != asset) ||
        (block.resourceWidth ?? 0) <= 0 ||
        (block.resourceHeight ?? 0) <= 0) {
      return null;
    }
    image = block;
  }
  return image?.id;
}

/// 每篇按原文块号独立记贴边方向。同一张图在正文再次出现时不能沿用题图的规则。
Map<String, int> chapterOpeningArtwork(
  DisplaySourceIndex source,
  ChapterContent content,
  Set<int> hidden,
  StyleTable styles,
  Map<String, Set<int>> pageBreaks,
  Map<String, int> indexById,
) {
  final blocks = content.blocks;
  int visible(int i) {
    while (hidden.contains(i)) {
      i++;
    }
    return i;
  }

  final first = visible(0);
  final json = content.displaySourceJson;
  final starts = publicationStartIndices(json);
  final result = <String, int>{};
  void check(int i, {bool requireHeading = false}) {
    if (i >= blocks.length) return;
    final image = blocks[i];
    if (image.kind != BlockKind.image ||
        (i != first && image.resourcePath == json?['coverImage'])) {
      return;
    }
    final chain = source.chainOfBlock(i);
    final edges = publicationImageBleed(image, chain, i, styles);
    if (edges == 0) return;
    // 书级重复模板只描述文件开头。后续篇目必须自己声明贴边。
    if (edges == null) {
      if (i != first || json?['repeatedOpening'] != true) return;
      final size = styles[image.styleId ?? 0].size;
      if (size.width is! PercentLength ||
          (size.width as PercentLength).value != 1 ||
          size.height?.isAuto == false) {
        return;
      }
    }
    if (requireHeading || edges == null) {
      final j = visible(i + 1);
      if (j >= blocks.length || blocks[j].kind != BlockKind.heading) return;
      // 已核实为从标题起页时，不能再把前一篇末尾的图片配给它。
      if (requireHeading &&
          (starts.contains(j) || pageBreaks[blocks[j].id]?.contains(0) == true)) {
        return;
      }
    }
    result[image.id] = edges ?? 7;
  }

  check(first);
  if (json?['coverPage'] == true) return result;
  for (final i in starts) {
    if (i > first) check(visible(i));
  }
  // 没有目录的书也可明确从题图起页。只在图后紧跟同页章题时认作篇首。
  for (final entry in pageBreaks.entries) {
    if (!entry.value.contains(0)) continue;
    final i = indexById[entry.key]!;
    if (i > first && !starts.contains(i)) check(i, requireHeading: true);
  }
  return result;
}
