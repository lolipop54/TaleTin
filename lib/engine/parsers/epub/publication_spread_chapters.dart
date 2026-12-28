import '../../../domain/models/book_document.dart';
import '../../../domain/models/display_source_index.dart';
import '../../../domain/services/toc_entry_index.dart';
import '../../normalization/locator_mapper.dart' show blockTextOf;
import '../../styles/chapter_styler.dart';
import '../../styles/style_box_value.dart' show FloatSpec, PositionSpec;
import '../../styles/style_table.dart';
import '../../styles/style_value.dart' show Length, LengthContext;

final _chapterNumber = RegExp(
  r'^(?:第[\d０-９〇零一二三四五六七八九十百千萬万兩两]+[章回]|chapter\b)',
  caseSensitive: false,
);
final _numberedTitle = RegExp(
  r'^(?:第[\d０-９〇零一二三四五六七八九十百千萬万兩两]+[章回](?:$|[\s、：:])|chapter\s+\d+\b)',
  caseSensitive: false,
);
const _chapterDigits = r'[\d０-９〇零一二三四五六七八九十百千萬万兩两]+';
final _prefixedChapterTitle = RegExp(
  '^(?:正文[\\s：:]+|第$_chapterDigits[卷册冊部集][^第]{0,48})'
  '第$_chapterDigits[章回](?:\$|[\\s、：:])',
);
final _frontMatter = RegExp(
  r'^(?:封面|扉页|书名页|版权(?:信息|页)?|目录|插图|注释|脚注|cover|title\s*page|copyright|contents|illustrations|footnotes)$',
  caseSensitive: false,
);
final _spaces = RegExp(r'\s+');
final _kindleSegment = RegExp(r'-s(\d{5,})\.html$');

bool isKindleContinuation(String href) {
  final number = _kindleSegment.firstMatch(href)?.group(1);
  return number != null && number != '00000';
}

String _titleKey(String text) => text.replaceAll(_spaces, '').toLowerCase();

Map<String, List<TocTitleRef>> publicationSpreadTitles(Object? toc) =>
    toc is! List
    ? const {}
    : collectTocTitles([
        for (final node in toc)
          if (node is Map) TocNode.fromJson(node.cast<String, Object?>()),
      ]);

List<String> declaredPublicationSpreadStarts(ChapterContent body) {
  final source = body.displaySourceJson;
  if (source?['coverPage'] == true) return const [];
  final starts = publicationStartIndices(source).toList()..sort();
  return [for (final index in starts) body.blocks[index].id];
}

/// 固定版式声明一直保存在导入清单里。打开单图章节时补给排版，
/// 旧书及命中的旧章节缓存也能直接使用原图和原来的定位。
ChapterContent withFixedImagePage(ChapterContent content) {
  if (content.blocks.length != 1 ||
      content.blocks.single.kind != BlockKind.image ||
      content.displaySourceJson?['fixedImagePage'] == true) {
    return content;
  }
  return ChapterContent(
    chapterId: content.chapterId,
    blocks: content.blocks,
    tables: content.tables,
    epubDetailsRevision: content.epubDetailsRevision,
    stylesJson: content.stylesJson,
    displaySourceJson: {...?content.displaySourceJson, 'fixedImagePage': true},
  );
}

/// 原书标记和目录核实过的篇首。单页、双页、滚动共用这些原文位置。
Set<int> publicationStartIndices(Map<String, Object?>? source) => {
  for (final row in source?['spreadChapters'] as List? ?? const [])
    row.first as int,
  ...((source?['tocSpreadStarts'] as List?)?.cast<int>() ?? const []),
};

/// 目录配页和实际排版只把独立横图作为贴边题图。返回 0 表示不贴边，
/// null 表示未声明，文件开头仍可沿用重复题图的判断。
int? publicationImageBleed(
  ContentBlock block,
  List<DisplayElement> chain,
  int image,
  StyleTable styles,
) {
  if ((block.resourceWidth ?? 0) <= (block.resourceHeight ?? 0) ||
      (block.resourceHeight ?? 0) == 0) {
    return 0;
  }
  int? edges;
  for (final e in chain) {
    final style = styles[e.styleId ?? 0];
    final flow = style.block;
    if (e.table != null ||
        flow.position == PositionSpec.absolute ||
        flow.position == PositionSpec.fixed ||
        (flow.float != null && flow.float != FloatSpec.none)) {
      return 0;
    }
    // 只读取单图容器和图片自己的声明，内层的 none 也能覆盖外层。
    if (e.firstBlock == image && e.lastBlock == image) {
      edges = style.size.bleed ?? edges;
    }
  }
  return edges == null ? null : edges & 7;
}

typedef _ArtworkHeading = ({ContentBlock image, ContentBlock heading});
final _openingPairs = Expando<Map<String, _ArtworkHeading>>();

/// 只认分页已核实的章首。图和紧随的章题共用一条记录，便于跳章时
/// 找图、显示图时查章名。小节或正文即使紧靠一幅普通插图也不会被提前。
({ContentBlock image, ContentBlock heading})? publicationArtworkHeading(
  ChapterContent body,
  String blockId,
) => (_openingPairs[body] ??= _indexArtworkHeadings(body))[blockId];

Map<String, _ArtworkHeading> _indexArtworkHeadings(ChapterContent body) {
  final source = body.displaySourceJson;
  final blocks = body.blocks;
  final pairs = <String, _ArtworkHeading>{};
  if (source == null || source['coverPage'] == true) return pairs;
  final starts = publicationStartIndices(source);
  final declaredEnds = {
    for (final range in source['spreadChapters'] as List? ?? const [])
      range.first as int: range.last as int,
  };
  for (final start in starts) {
    final image = blocks[start];
    if (image.kind != BlockKind.image) continue;
    var i = start + 1;
    while (i < blocks.length && _blankBeforeHeading(blocks[i])) {
      i++;
    }
    if (i == blocks.length ||
        starts.contains(i) ||
        !_artworkHeading(blocks[i])) {
      continue;
    }
    final end = declaredEnds[start];
    if (end != null && end < i) continue;
    final heading = blocks[i];
    pairs[image.id] = pairs[heading.id] = (image: image, heading: heading);
  }
  return pairs;
}

bool _blankBeforeHeading(ContentBlock block) =>
    block.kind == BlockKind.paragraph &&
    block.inlineImages.isEmpty &&
    block.runLength == 0;

bool _artworkHeading(ContentBlock block) {
  if (block.kind != BlockKind.paragraph) {
    return block.kind == BlockKind.heading || block.kind == BlockKind.quote;
  }
  final text = blockTextOf(block).trim();
  return _numberedTitle.hasMatch(text) || _prefixedChapterTitle.hasMatch(text);
}

/// 目录位置只提供章首候选。正文中的独立同名标题负责确认，
/// 正文块号、书签锚点和已有章节 ID 仍来自原转换结果。
ChapterContent withPublicationSpreadChapters(
  ChapterContent content,
  List<TocTitleRef> titles, {
  Map<String, double?>? positions,
  bool continuation = false,
  bool fixedLayout = false,
}) {
  if (fixedLayout) content = withFixedImagePage(content);
  final source = content.displaySourceJson;
  if (source?['coverPage'] == true || content.pdfPage != null) {
    return content;
  }
  final ranges = source?['spreadChapters'] as List? ?? const [];
  // Kindle 分段会补回上一段尚未关闭的祖先标签。续段开头的
  // chapter 容器可能是补回的，需再用这一段自己的目录标题核实。
  final explicit = continuation && ranges.any((range) => range.first == 0)
      ? ranges.where((range) => range.first != 0).toList()
      : ranges;
  final saved = (source?['tocSpreadStarts'] as List?)?.cast<int>();
  if (saved != null &&
      source?['openingImagesRevision'] == 4 &&
      identical(explicit, ranges)) {
    return content;
  }
  final confirmed =
      saved ?? _confirmedStarts(content, titles, explicit, positions);
  final starts = _includeOpeningImages(
    content,
    confirmed,
    explicit,
    continuation,
  );
  if (starts.isEmpty && identical(explicit, ranges)) {
    return content;
  }
  return ChapterContent(
    chapterId: content.chapterId,
    blocks: content.blocks,
    tables: content.tables,
    epubDetailsRevision: content.epubDetailsRevision,
    pdfPage: content.pdfPage,
    stylesJson: content.stylesJson,
    displaySourceJson: {
      ...?source,
      if (!identical(explicit, ranges)) 'spreadChapters': explicit,
      'tocSpreadStarts': starts,
      'openingImagesRevision': 4,
    },
  );
}

List<int> _includeOpeningImages(
  ChapterContent content,
  List<int> starts,
  List<dynamic> explicit,
  bool continuation,
) {
  if (starts.isEmpty) return starts;
  final blocks = content.blocks;
  final json = content.displaySourceJson;
  late final source = DisplaySourceIndex.fromJson(json);
  late final styles = ChapterStyler.layoutTableOf(content);
  late final breaks = publicationPageBreaks(source, styles);
  bool blank(int i) => _blankBeforeHeading(blocks[i]);

  List<int>? result;
  final knownArt = <String, Set<String>>{};
  final titleImages = <int>{};
  final repeated = <String, int>{};
  final candidates =
      <
        ({
          int position,
          int image,
          String path,
          String shape,
          bool freshPage,
          bool joinsTitle,
        })
      >[];
  for (final (position, start) in starts.indexed) {
    // 老书可能只有首篇已存成图的位置。恢复紧随的章题，让它也能作为比对依据。
    var title = start;
    if (blocks[start].kind == BlockKind.image) {
      title++;
      while (title < blocks.length && blank(title)) {
        title++;
      }
      if (title >= blocks.length) continue;
    }
    if (!_artworkHeading(blocks[title])) continue;
    var image = title - 1;
    while (image >= 0 && blank(image)) {
      image--;
    }
    if (image < 0 ||
        (position > 0 && image <= starts[position - 1]) ||
        blocks[image].kind != BlockKind.image ||
        blocks[image].resourcePath == null ||
        explicit.any((range) => image >= range.first && image <= range.last)) {
      continue;
    }
    var before = image - 1;
    while (before >= 0 && blank(before)) {
      before--;
    }
    final imageChain = source?.chainOfBlock(image) ?? const <DisplayElement>[];
    final titleChain = source?.chainOfBlock(title) ?? const <DisplayElement>[];
    if (imageChain.any((e) {
      final position = styles[e.styleId ?? 0].block.position;
      return position == PositionSpec.absolute ||
          position == PositionSpec.fixed;
    })) {
      continue;
    }
    final sharedOpening = titleChain.any(
      (e) =>
          e.firstBlock == image &&
          const {'div', 'section', 'article', 'header'}.contains(e.tag),
    );
    final separated = _breakBetween(breaks, image, title);
    final startsDocument = !continuation && before < 0 && !separated;
    final usesCover = blocks[image].resourcePath == json?['coverImage'];
    // 简介可把真正的封面图缩小后再用一次。只接受正文文件开头与标题连排的
    // 这一次引用，不能据此把后文重复的封面素材也推断成章首。
    if (usesCover && !startsDocument) continue;
    final known = sharedOpening || startsDocument;
    if (known && start != image) (result ??= starts.toList())[position] = image;
    if (separated || usesCover) continue;

    final shape = _siblingArtworkShape(imageChain, titleChain, image, title);
    if (shape == null) continue;
    // 图前另起一页、明确贴纸边且紧接已核实的章题。每篇即使换图、换样式，
    // 双页配对和目录跳转也应从图开始，不能把题图单独留给上一篇。
    final freshPage = breaks.contains(image);
    if (!known && freshPage) {
      final edges = publicationImageBleed(
        blocks[image],
        imageChain,
        image,
        styles,
      );
      if (edges != null && edges != 0) {
        (result ??= starts.toList())[position] = image;
      }
    }
    if (starts.length == 1) continue;
    titleImages.add(image);
    final path = blocks[image].resourcePath!;
    if (known) {
      (knownArt[shape] ??= {}).add(path);
      continue;
    }
    final joinsTitle =
        imageChain.any((e) {
          if (e.firstBlock != image || e.lastBlock != image) return false;
          final flow = styles[e.styleId ?? 0].block;
          return _avoidPageBreak(flow.breakAfter) ||
              _negativeMargin(flow.margin?.bottom);
        }) ||
        titleChain.any((e) {
          if (e.firstBlock != title) return false;
          final flow = styles[e.styleId ?? 0].block;
          return _avoidPageBreak(flow.breakBefore) ||
              _negativeMargin(flow.margin?.top);
        });
    if (freshPage && joinsTitle) {
      repeated.update(shape, (n) => n + 1, ifAbsent: () => 1);
    }
    candidates.add((
      position: position,
      image: image,
      shape: shape,
      path: path,
      freshPage: freshPage,
      joinsTitle: joinsTitle,
    ));
  }
  // 相邻或重复本身不能证明归属。已有可靠章首可比对同图；换图还要有
  // 书内排版依据。没有可靠首篇作参照时，两处都须明确从图起页并接向章题。
  // 同一素材也用于正文插画时，文件名不能证明归属。仅靠复用素材推断时才扫正文块。
  late final bodyArt = {
    for (final (i, block) in blocks.indexed)
      if (block.kind == BlockKind.image && !titleImages.contains(i))
        block.resourcePath,
    for (final block in blocks)
      for (final image in block.inlineImages) image.resourcePath,
  };
  for (final c in candidates) {
    final known = knownArt[c.shape];
    if ((known != null &&
            (c.joinsTitle ||
                (known.contains(c.path) && !bodyArt.contains(c.path)))) ||
        (c.freshPage && c.joinsTitle && (repeated[c.shape] ?? 0) >= 2)) {
      (result ??= starts.toList())[c.position] = c.image;
    }
  }
  return result ?? starts;
}

bool _forcedPageBreak(String? value) => value == 'page' || value == 'always';

bool _avoidPageBreak(String? value) =>
    value == 'avoid' || value == 'avoid-page';

/// 章首插图与正文分段共用已解析的原书换页位置。数字表示新页第一个正文块的下标。
Set<int> publicationPageBreaks(DisplaySourceIndex? source, StyleTable styles) {
  final breaks = <int>{};
  for (final e in source?.elements ?? const <DisplayElement>[]) {
    final flow = styles[e.styleId ?? 0].block;
    if (e.tag == 'mbp:pagebreak' || _forcedPageBreak(flow.breakBefore)) {
      breaks.add(
        e.tag == 'mbp:pagebreak' ? e.anchor : e.firstBlock ?? e.anchor,
      );
    }
    if (e.lastBlock != null && _forcedPageBreak(flow.breakAfter)) {
      breaks.add(e.lastBlock! + 1);
    }
  }
  return breaks;
}

bool _breakBetween(Set<int> breaks, int image, int title) {
  for (var i = image + 1; i <= title; i++) {
    if (breaks.contains(i)) return true;
  }
  return false;
}

// 这里仅检查外边距的正负。每种相对单位都有正参照值，无须预先测量屏幕。
bool _negativeMargin(Length? margin) =>
    margin != null &&
    !margin.isAuto &&
    margin.resolve(
          const LengthContext(
            fontSize: 1,
            rootFontSize: 1,
            reference: 1,
            viewportWidth: 1,
            viewportHeight: 1,
          ),
        ) <
        0;

/// 从共同祖先的两个子元素开始比较标签和已算好的样式。图所在的分支若还
/// 包着前文或图注，即使最后一张图紧贴下一章，也仍是前一组图文的一部分。
String? _siblingArtworkShape(
  List<DisplayElement> images,
  List<DisplayElement> titles,
  int image,
  int title,
) {
  var i = 0;
  while (i < images.length &&
      i < titles.length &&
      images[i].id == titles[i].id) {
    i++;
  }
  if (i == 0 ||
      i == images.length ||
      i == titles.length ||
      images[i].firstBlock != image ||
      images[i].lastBlock != image ||
      titles[i].firstBlock != title) {
    return null;
  }
  String branch(List<DisplayElement> chain) =>
      chain.skip(i).map((e) => '${e.tag}:${e.styleId ?? 0}').join('/');
  return '${branch(images)}|${branch(titles)}';
}

List<int> _confirmedStarts(
  ChapterContent content,
  List<TocTitleRef> titles,
  List<dynamic> explicit,
  Map<String, double?>? positions,
) {
  final wanted = <String, List<TocTitleRef>>{};
  for (final title in titles) {
    if (_frontMatter.hasMatch(title.title.trim())) continue;
    (wanted[_titleKey(title.title)] ??= []).add(title);
  }
  if (wanted.isEmpty) return const [];

  final blocks = content.blocks;
  final total = content.textLength;
  final anchoredOffsets = {
    for (final title in titles)
      if (positions?[title.anchorId] case final fraction?)
        (fraction * total).round(),
  }.toList()..sort();
  final anchoredChapters = <int>{};
  final matches = <TocTitleRef, List<({int index, int rank})>>{};
  var offset = 0, anchorIndex = 0;
  var sawText = false;
  var hasBodyText = false;
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    final start = offset;
    offset += block.textLength;
    final quote = block.kind == BlockKind.quote;
    if (block.kind != BlockKind.paragraph &&
        block.kind != BlockKind.heading &&
        !quote) {
      if (block.runLength > 0 &&
          (block.kind == BlockKind.listItem ||
              block.kind == BlockKind.codeBlock)) {
        sawText = hasBodyText = true;
      }
      continue;
    }
    // 目录标题很短。跳过长正文段，避免为目录匹配反复复制整段文字。
    final text = block.runLength <= 240 ? blockTextOf(block).trim() : '';
    final atStart = !sawText;
    if (block.runLength > 0 && (text.isNotEmpty || block.runLength > 240)) {
      sawText = true;
    }
    if (block.kind == BlockKind.paragraph &&
        (block.runLength > 240 ||
            (text.isNotEmpty && !wanted.containsKey(_titleKey(text))))) {
      hasBodyText = true;
    }
    if (quote ||
        (block.kind == BlockKind.paragraph &&
            _prefixedChapterTitle.hasMatch(text))) {
      // 引用和带「正文」或卷名的普通段落只按同名目录和精确锚点核实，
      // 避免把同名引文、目录导航或正文里的小标题当作章首。
      final names = text.isEmpty ? null : wanted[_titleKey(text)];
      if (names == null ||
          text.length > 96 ||
          block.runs.any((run) => run.link != null || run.footnote) ||
          explicit.any((range) => i >= range.first && i <= range.last)) {
        hasBodyText |= block.runLength > 0;
        continue;
      }
      var verified = false;
      for (final title in names) {
        final fraction = positions?[title.anchorId];
        if (fraction == null) continue;
        final target = (fraction * total).round();
        if (target < start - 8 || target >= offset) continue;
        (matches[title] ??= []).add((index: i, rank: 0));
        verified = true;
      }
      hasBodyText |= !verified && block.runLength > 0;
      continue;
    }
    if (text.isEmpty) continue;
    final numbered = _chapterNumber.hasMatch(text);
    final heading = block.kind == BlockKind.heading;
    if (!numbered && !heading && !atStart) continue;
    // 有些 MOBI 将一整卷的目录标题写成同名，实际锚点仍紧贴不同的正文回目。
    // 只接受紧邻锚点的独立编号标题，正文中的句子、目录链接和空锚点不另起双页。
    while (anchorIndex < anchoredOffsets.length &&
        anchoredOffsets[anchorIndex] < start - 8) {
      anchorIndex++;
    }
    if (anchorIndex < anchoredOffsets.length &&
        anchoredOffsets[anchorIndex] <= start + 8 &&
        text.length <= 96 &&
        _numberedTitle.hasMatch(text) &&
        block.runs.every((run) => run.link == null) &&
        i + 1 < blocks.length &&
        !explicit.any((r) => i >= r.first && i <= r.last)) {
      anchoredChapters.add(i);
    }
    final exact = _titleKey(text);
    final names =
        wanted[exact] ??
        (heading ? wanted[_titleKey(tocHeadingWithoutNumber(text))] : null);
    if (names == null) continue;
    // 显式章节里的小标题即便也出现在目录里，仍是该章的一部分。
    if (explicit.any((range) => i >= range.first && i <= range.last)) continue;
    for (final title in names) {
      final fragment = title.anchorId;
      final fraction = positions?[fragment];
      if (fragment == null || fragment.isEmpty) {
        if (!atStart) continue;
      } else if (fraction != null) {
        // 原书锚点可在标题前的容器，也可能落在同名标题之外的正文。
        final target = (fraction * total).round();
        if (target < start - 32 || target > offset) continue;
      } else if (!(numbered || (heading && atStart))) {
        continue;
      }
      (matches[title] ??= []).add((
        index: i,
        rank: numbered || !heading ? 0 : block.level ?? 6,
      ));
    }
  }
  if (!hasBodyText) return const [];
  final unique = matches.values
      .where((entries) => entries.length == 1)
      .map((entries) => entries.single)
      .toList();
  if (unique.isEmpty) return anchoredChapters.toList();
  final shallowest = unique
      .map((match) => match.rank)
      .reduce((a, b) => a < b ? a : b);
  return {
    ...anchoredChapters,
    for (final match in unique)
      if (match.rank == shallowest) match.index,
  }.toList()..sort();
}
