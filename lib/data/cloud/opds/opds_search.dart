part of 'opds_parser.dart';

const _badSearch = CloudError('书库未提供可用的搜索地址');

OpdsSearch parseSearchDescription(Uri url, Uint8List bytes) {
  try {
    final text = utf8.decode(bytes);
    if (text.contains('<!DOCTYPE')) throw _badSearch;
    final root = XmlDocument.parse(text).rootElement;
    if (root.name.local != 'OpenSearchDescription') throw _badSearch;
    for (final item in root.all('Url')) {
      final type = item.attr('type').split(';').first.trim().toLowerCase();
      if (!const {
        'application/atom+xml',
        'application/opds+json',
        'application/xml',
        'application/json',
        'text/xml',
        '',
      }.contains(type)) {
        continue;
      }
      final template = templateText(item.attr('template'));
      if (template.contains('searchTerms') || template.contains('query')) {
        return OpdsSearch(item.base(root.base(url)), template);
      }
    }
  } on Exception {
    throw _badSearch;
  }
  throw _badSearch;
}

/// 支持 1.x 的 /search/{searchTerms}、?q={searchTerms} 以及 2.0 的
/// {?query,title,author} 与 {&query}。只传用户填写的字段，不能重复编码原有参数。
Uri opdsSearchUrl(OpdsSearch search, String input, {String? field}) {
  final keyword = input.trim();
  if (keyword.isEmpty || search.description) throw _badSearch;
  if (field != null && !search.fields.contains(field)) throw _badSearch;
  final template = templateText(search.href);
  var hasQuery = template.split('{').first.contains('?');
  var used = false;
  String expand(Match match) {
    final op = match[1]!;
    final fields = match[2]!.split(',');
    final parts = <String>[];
    for (var name in fields) {
      final optional = name.endsWith('?');
      if (optional) name = name.substring(0, name.length - 1);
      final matches = field == null
          ? const {'searchTerms', 'query', 'q'}.contains(name)
          : name == field;
      final value = matches
          ? keyword
          : switch (name) {
              'count' => optional ? '' : '50',
              'startIndex' || 'startPage' => optional ? '' : '1',
              'inputEncoding' || 'outputEncoding' => 'UTF-8',
              'language' => optional ? '' : '*',
              _ => '',
            };
      if (value.isEmpty) continue;
      if (matches) used = true;
      final encoded = Uri.encodeComponent(value);
      if (op == '?' || op == '&') {
        parts.add('$name=$encoded');
      } else {
        parts.add(encoded);
      }
    }
    if (parts.isEmpty) return '';
    if (op == '?' || op == '&') {
      final prefix = hasQuery ? '&' : '?';
      hasQuery = true;
      return '$prefix${parts.join('&')}';
    }
    return '$op${parts.join(op == '/' ? '/' : ',')}';
  }

  final text = template.replaceAllMapped(
    RegExp(r'\{([?&/]?)([^{}]+)\}'),
    expand,
  );
  final url = opdsUrl(search.base, text);
  if (!used || url == null) throw _badSearch;
  return url;
}
