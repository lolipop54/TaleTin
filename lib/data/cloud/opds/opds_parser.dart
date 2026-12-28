import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../../../domain/models/book.dart';
import '../../../domain/models/opds_catalog.dart';
import '../remote_file.dart';
import 'opds_urls.dart';

part 'opds_atom.dart';
part 'opds_json.dart';
part 'opds_search.dart';

const _badFeed = CloudError('未读到 OPDS 书目，请检查地址和登录状态');

/// 兼容反向代理返回 text/plain 或 application/octet-stream 的书目。
/// 只接受 Atom / OPDS 根元素，避免把 HTTP 200 的登录页当成空书库。
OpdsCatalog parseOpds(Uri url, Uint8List bytes) {
  try {
    final text = utf8.decode(bytes).trimLeft();
    if (text.startsWith('{')) return _jsonFeed(url, _map(jsonDecode(text)));
    if (!text.startsWith('<') || text.contains('<!DOCTYPE')) throw _badFeed;
    return _atomFeed(url, XmlDocument.parse(text).rootElement);
  } on CloudError {
    rethrow;
  } on Exception {
    throw _badFeed;
  }
}

int? _number(Object? value) {
  final n = int.tryParse('$value');
  return n != null && n >= 0 ? n : null;
}

String _plain(String value) {
  if (!value.contains('<') && !value.contains('&')) return value.trim();
  final doc = html.parseFragment(value);
  for (final item in doc.querySelectorAll(
    'style,script,iframe,object,template',
  )) {
    item.remove();
  }
  for (final item in doc.querySelectorAll('br,p,li,div,h1,h2,h3')) {
    item.append(html.parseFragment('\n'));
  }
  return (doc.text ?? '')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n\s*\n+'), '\n\n')
      .trim();
}

/// 格式首先看书库声明，很多服务的实际下载路径以数字结尾。
BookFormat? opdsFormat(String type, Uri url, {String name = ''}) {
  final mime = type.split(';').first.toLowerCase().trim();
  final format = switch (mime) {
    'application/epub+zip' || 'application/epub' => BookFormat.epub,
    'text/plain' || 'application/txt' => BookFormat.txt,
    'application/x-mobipocket-ebook' ||
    'application/mobi' ||
    'application/x-mobi' => BookFormat.mobi,
    'application/vnd.amazon.ebook' ||
    'application/x-mobi8-ebook' ||
    'application/x-azw3' ||
    'application/azw3' => BookFormat.azw3,
    'application/pdf' || 'application/x-pdf' => BookFormat.pdf,
    'application/vnd.comicbook+zip' ||
    'application/x-cbz' ||
    'application/cbz' ||
    'application/x-cbr+zip' => BookFormat.cbz,
    'application/zip' || 'application/x-zip-compressed' => BookFormat.zip,
    _ => null,
  };
  if (mime == 'text/html' || mime == 'application/xhtml+xml') return null;
  final filename = name.isNotEmpty ? name : url.pathSegments.lastOrNull ?? '';
  final extension = filename.split('.').last.toLowerCase();
  final fromName = BookFormat.fromCode(extension);
  // 部分服务器把 AZW3 标为 MOBI，把 CBZ、EPUB 统一标为 ZIP。
  if (fromName != null &&
      (format == null ||
          format == BookFormat.zip ||
          format.isMobi && fromName.isMobi)) {
    return fromName;
  }
  return format;
}

class _Link {
  _Link(
    this.base,
    this.href,
    this.rels, {
    this.type = '',
    this.title = '',
    this.length,
    this.count,
    this.pages,
    this.facet = '',
    this.active = false,
    this.indirect = false,
  });
  final Uri base;
  final String href, type, title, facet;
  final Set<String> rels;
  final int? length, count, pages;
  final bool active, indirect;
  late final Uri? url = opdsUrl(base, href);
  bool has(String rel) => rels.contains(rel);
  String get mime => type.split(';').first.toLowerCase().trim();
  bool get catalog => const {
    'application/atom+xml',
    'application/opds+json',
    'application/xml',
    'text/xml',
    'application/json',
  }.contains(mime);
  bool get detail =>
      mime == 'application/divina+json' &&
          (has('self') || has('alternate') || acquisition) ||
      (has('alternate') || has('self')) &&
          (mime == 'application/opds-publication+json' ||
              mime == 'application/atom+xml' &&
                  type.toLowerCase().contains('entry'));
  bool get acquisition =>
      has('acquisition') ||
      has('download') ||
      has('open-access') ||
      has('http://opds-spec.org/acquisition') ||
      has('http://opds-spec.org/acquisition/open-access');
  bool get stream => has('http://vaemendis.net/opds-pse/stream');
  bool get restricted =>
      indirect ||
      const {
        'application/vnd.adobe.adept+xml',
        'application/vnd.readium.lcp.license.v1.0+json',
      }.contains(mime) ||
      rels.any(
        (rel) => const {
          'sample',
          'preview',
          'borrow',
          'buy',
          'subscribe',
        }.contains(rel.split('/').last),
      );
  bool get thumbnail =>
      has('http://opds-spec.org/image/thumbnail') ||
      has('http://opds-spec.org/thumbnail') ||
      has('thumbnail');
  bool get cover =>
      has('http://opds-spec.org/image') ||
      has('http://opds-spec.org/cover') ||
      has('cover');
}

Set<String> _rels(String raw) => raw
    .toLowerCase()
    .replaceAll('https://opds-spec.org/', 'http://opds-spec.org/')
    .replaceAll('https://vaemendis.net/', 'http://vaemendis.net/')
    .split(RegExp(r'\s+'))
    .where((v) => v.isNotEmpty)
    .toSet();

Uri? _target(List<_Link> links, String rel) =>
    links.where((l) => l.has(rel) && l.url != null).firstOrNull?.url;

OpdsSearch? _search(List<_Link> links) {
  for (final link in links.where((l) => l.has('search'))) {
    if (link.mime == 'text/html') continue;
    final href = templateText(link.href);
    if (href.contains('{')) {
      final fields = <String>{
        for (final match in RegExp(r'\{[?&/]?([^{}]+)\}').allMatches(href))
          for (final field in match[1]!.split(','))
            field.replaceFirst(RegExp(r'\?$'), ''),
      };
      return OpdsSearch(link.base, href, fields: fields.toList());
    }
    if (link.url != null) return OpdsSearch(link.base, href, description: true);
  }
  return null;
}

OpdsBook _publication({
  required Uri origin,
  required String id,
  required String title,
  required List<_Link> links,
  required String author,
  required String summary,
  required String publisher,
  required String language,
  required String published,
  required List<String> categories,
  Uri? cover,
  Uri? thumbnail,
  List<Uri>? pageUrls,
}) {
  final files = <OpdsFile>[];
  final unknown = <Uri>{};
  final seen = <(Uri, BookFormat, bool)>{};
  Uri? detail;
  for (final link in links) {
    final url = link.url;
    if (url == null) continue;
    if (link.thumbnail) thumbnail ??= url;
    if (link.cover) cover ??= url;
    if (link.restricted) continue;
    if (link.detail) detail ??= url;
    final pages = link.pages ?? 0;
    if (link.stream &&
        pages > 0 &&
        pages <= 100000 &&
        templateText(url.toString()).contains('{pageNumber}')) {
      if (seen.add((url, BookFormat.cbz, true))) {
        files.add(
          OpdsFile(
            url: url,
            format: BookFormat.cbz,
            pages: pages,
            title: link.title,
          ),
        );
      }
      continue;
    }
    // 购买、借阅、样章、DRM 授权和间接获取入口都不能当作整本电子书。
    if (!link.acquisition ||
        link.mime == 'text/html' ||
        link.mime == 'application/xhtml+xml') {
      continue;
    }
    final format = opdsFormat(link.type, url);
    if (format != null && seen.add((url, format, false))) {
      files.add(
        OpdsFile(
          url: url,
          format: format,
          mediaType: link.mime,
          title: link.title,
          size: link.length,
        ),
      );
    } else if (format == null &&
        const {
          '',
          'application/octet-stream',
          'binary/octet-stream',
        }.contains(link.mime)) {
      unknown.add(url);
    }
  }
  if (pageUrls != null && !files.any((file) => file.streaming)) {
    files.add(
      OpdsFile(
        url: detail ?? origin,
        format: BookFormat.cbz,
        pages: pageUrls.length,
        pageUrls: pageUrls,
      ),
    );
  }
  return OpdsBook(
    origin: origin,
    identifier: id,
    title: title,
    author: author,
    summary: _plain(summary),
    publisher: publisher,
    published: published,
    language: language,
    categories: categories,
    files: files,
    untyped: unknown.difference({for (final key in seen) key.$1}).toList(),
    cover: cover,
    thumbnail: thumbnail,
    detail: detail,
  );
}
