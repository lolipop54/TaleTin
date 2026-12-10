import '../../domain/models/book_document.dart';
import '../../domain/models/source_content_index.dart';
import '../../engine/parsers/epub/epub_parser.dart';
import '../../engine/parsers/epub/publication_spread_chapters.dart';

/// 阅读目录所需的清单资料和已解析索引，不把同一索引再编码/解析一遍。
/// 新清单只传目录所需字段；旧书要修复目录时，data 保留完整原始清单。
class ChapterManifest {
  ChapterManifest(this.data, [SourceContentIndex? index]) : _index = index;

  final Map<String, dynamic> data;
  SourceContentIndex? _index;
  late final spreadTitles = publicationSpreadTitles(data['toc']);
  bool get fixedLayout =>
      (data['warnings'] as List?)?.contains(EpubParser.warningFixedLayout) ==
      true;

  SourceContentIndex? get sourceIndex {
    final raw = data['sourceIndex'];
    return _index ??= raw is Map
        ? SourceContentIndex.fromJson(raw.cast<String, dynamic>())
        : null;
  }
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
