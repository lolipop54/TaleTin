import 'epub_archive.dart';

/// 从章节 HTML 里找出引用的样式文件（按出现顺序）。
List<String> linkedStyleSheets(String source) {
  const linkTag = r'<link\b[^>]*>';
  final relStyle = RegExp(
    r'''rel\s*=\s*["']?[^"'>]*stylesheet''',
    caseSensitive: false,
  );
  final hrefPattern = RegExp(
    r'''href\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  final result = <String>[];
  for (final match in RegExp(
    linkTag,
    caseSensitive: false,
  ).allMatches(source)) {
    final tag = match.group(0)!;
    if (!relStyle.hasMatch(tag)) continue;
    final href = hrefPattern.firstMatch(tag)?.group(1);
    if (href != null && href.trim().isNotEmpty) result.add(href.trim());
  }
  return result;
}

/// 章节内联的 `<style>` 内容，按出现顺序。
List<String> inlineStyleBlocks(String source) => [
  for (final match in RegExp(
    r'<style\b[^>]*>(.*?)</style>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(source))
    match.group(1)!,
];

/// 一节样式来源：外链文件或内联 `<style>`，顺序就是它们在 HTML 里出现的顺序。
class StyleTag {
  const StyleTag({required this.inline, required this.value});
  final bool inline;

  /// 外链是 href；内联是 CSS 文本。
  final String value;
}

/// 把 `<link rel=stylesheet>` 和 `<style>` 按真实出现位置交替列出。
///
/// 旧实现先把所有外链收完再收内联，遇到 `<style>…</style><link …>` 时
/// 覆盖顺序会反；CSS 层叠必须按文档顺序。
List<StyleTag> styleTagsInOrder(String source) {
  final pattern = RegExp(
    r'<link\b[^>]*>|<style\b[^>]*>(.*?)</style>',
    caseSensitive: false,
    dotAll: true,
  );
  final relStyle = RegExp(
    r'''rel\s*=\s*["']?[^"'>]*stylesheet''',
    caseSensitive: false,
  );
  final hrefPattern = RegExp(
    r'''href\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  final result = <StyleTag>[];
  for (final match in pattern.allMatches(source)) {
    final tag = match.group(0)!;
    if (tag.toLowerCase().startsWith('<link')) {
      if (!relStyle.hasMatch(tag)) continue;
      final href = hrefPattern.firstMatch(tag)?.group(1);
      if (href != null && href.trim().isNotEmpty) {
        result.add(StyleTag(inline: false, value: href.trim()));
      }
    } else {
      result.add(StyleTag(inline: true, value: match.group(1) ?? ''));
    }
  }
  return result;
}

// 这里只找需要读入的文件，语法校验、条件及实际展开由 Rust tokenizer 负责。
// 注释和普通字符串整段跳过，带引号的 URL 保留内部空格。
final _cssImportTokens = RegExp(
  r'''/\*[\s\S]*?\*/|@import\b(?:\s|/\*[\s\S]*?\*/)*(?:url\(\s*)?(?:"([^"\r\n]*)"|'([^'\r\n]*)'|([^"')\s;]+))|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*' '''
      .trimRight(),
  caseSensitive: false,
);

/// 需要异步预取的网盘章节与本地解析器使用相同的 @import 路径规则。
Iterable<String> importedStyleSheets(String path, String text) sync* {
  for (final match in _cssImportTokens.allMatches(text)) {
    final target = match.group(1) ?? match.group(2) ?? match.group(3);
    if (target == null) continue;
    final entry = resolveEntryPath(path, target);
    if (entry != null) yield entry;
  }
}

/// 按 HTML 里 `<link>`／`<style>` 的真实顺序读出全部原始 CSS。
///
/// 外链文本同时放进 [cssFiles]，让 Rust 在规则原位置展开 `@import`；调用方
/// 还可以额外提供书内其它 CSS（导入/读章时从归档列一次）。
({List<Map<String, Object>> sources, Map<String, String> files})
resolvePublicationCssSources(
  String basePath,
  List<dynamic> tags, {
  String? Function(String)? styleTextResolver,
  Map<String, String> cssFiles = const {},
}) {
  String? resolver(String path) =>
      cssFiles[path] ?? styleTextResolver?.call(path);
  final files = Map<String, String>.from(cssFiles);
  final sources = <Map<String, Object>>[];
  final seenImports = <String>{};
  void addImports(String path, String text) {
    // 只递归读取本章真正会展开的 @import，不把全书 CSS 都塞进每次转换的元数据。
    for (final entry in importedStyleSheets(path, text)) {
      if (!seenImports.add(entry)) continue;
      final imported = resolver(entry);
      if (imported == null) continue;
      files[entry] = imported;
      addImports(entry, imported);
    }
  }

  for (final raw in tags) {
    final tag = (raw as Map).cast<String, dynamic>();
    final value = tag['value'] as String;
    final media = (tag['media'] as String? ?? '').trim();
    String conditioned(String text) =>
        media.isEmpty ? text : '@media $media {$text}';
    if (tag['inline'] == true) {
      if (value.trim().isEmpty) continue;
      sources.add({
        'path': basePath,
        'text': conditioned(value),
        'inline': true,
      });
      addImports(basePath, value);
    } else {
      final entry = resolveEntryPath(basePath, value);
      if (entry == null) continue;
      final text = resolver(entry);
      if (text == null) continue;
      files[entry] = text;
      sources.add({'path': entry, 'text': conditioned(text), 'inline': false});
      addImports(entry, text);
    }
  }
  return (sources: sources, files: files);
}
