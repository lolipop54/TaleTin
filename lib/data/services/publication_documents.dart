import '../../engine/parsers/epub/footnote_typography.dart';
import 'epub_source_repository.dart';
import 'publication_font_loader.dart' show FontResourceReader;

/// 只借用当前已打开的资源。找不到时继续走原来的文件、字体缓存入口。
abstract interface class PublicationResources {
  PublicationDocuments? documentsOf(String id);
  ({Object identity, FontResourceReader read})? fontsOf(String id);
}

/// 章节内容和独立注释文档共用的书内寻址规则。文件路径永远是包内路径。
class PublicationDocuments {
  const PublicationDocuments({
    required this.identity,
    required this.ordinal,
    required this.document,
    this.target,
    this.prepare,
    this.styled,
  });
  final Object identity;
  final int? Function(String path) ordinal;
  final Future<String?> Function(String path) document;
  final Future<String> Function(String path, String fragment)? target;
  final Future<void> Function(int ordinal)? prepare;
  final Future<StyledFootnote?> Function(
    String path,
    String fragment,
    String? note,
    FootnoteEnvironment environment,
  )?
  styled;

  factory PublicationDocuments.fromSession(EpubSourceSession source) =>
      PublicationDocuments(
        identity: source,
        ordinal: source.ordinalOfEntry,
        document: (path) async {
          final at = source.ordinalOfEntry(path);
          return at == null ? null : source.chapterDocument(at);
        },
        styled: (path, fragment, note, env) async {
          final at = source.ordinalOfEntry(path);
          return at == null
              ? null
              : source.styledFootnote(at, fragment, note, env);
        },
      );
}
