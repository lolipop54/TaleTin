part of 'opds_parser.dart';

typedef _Json = Map<String, dynamic>;
_Json _map(Object? item) => item is _Json ? item : const {};
List _items(Object? item) => item is List ? item : [?item];
Iterable<_Json> _objects(Object? list) => _items(list).whereType<_Json>();

// Readium 的标题既可能是单个字符串，也可能是一组多语言名称。
String _name(Object? v) {
  if (v is String) return v.trim();
  if (v is num) return v.toString();
  if (v is List) {
    return v.map(_name).where((s) => s.isNotEmpty).toSet().join('、');
  }
  final data = _map(v);
  if (data.isEmpty) return '';
  return _name(
    data['name'] ??
        data['zh-Hans'] ??
        data['zh-CN'] ??
        data['zh'] ??
        data['en'] ??
        data.values.firstOrNull,
  );
}

List<_Link> _links(Uri base, Object? items) {
  final result = <_Link>[];
  for (final item in _objects(items)) {
    final href = _name(item['href']);
    if (href.isEmpty) continue;
    final props = _map(item['properties']);
    final rels = _rels(_items(item['rel']).join(' '));
    result.add(
      _Link(
        base,
        href,
        rels,
        type: _name(item['type']),
        title: _name(item['title']),
        length: _number(
          item['length'] ?? props['length'] ?? props['contentSize'],
        ),
        count: _number(props['numberOfItems'] ?? item['numberOfItems']),
        pages: _number(props['count'] ?? item['count']),
        active: rels.contains('self') || props['active'] == true,
        indirect: _items(props['indirectAcquisition']).isNotEmpty,
      ),
    );
  }
  return result;
}

List<OpdsLink> _navigation(List<_Link> links) => [
  for (final link in links)
    if (link.url != null && link.mime != 'text/html' && link.title.isNotEmpty)
      OpdsLink(link.title, link.url!, count: link.count, active: link.active),
];

// 只接受完全由图片组成、顺序明确的清单。过滤中间的非图片资源会改变页码，
// 因此混排的 WebPub 一律走原件阅读或下载，不能把封面当作整本漫画。
List<Uri>? _pictureOrder(Uri base, Object? order) {
  if (order is! List || order.isEmpty || order.length > 100000) return null;
  final pages = <Uri>[];
  for (final resource in order) {
    final item = _map(resource);
    final type = _name(item['type']).split(';').first.trim().toLowerCase();
    if (!const {
      'image/jpeg',
      'image/png',
      'image/webp',
      'image/gif',
      'image/bmp',
    }.contains(type)) {
      return null;
    }
    final link = opdsUrl(base, _name(item['href']));
    if (link == null) return null;
    pages.add(link);
  }
  return pages;
}

OpdsBook _jsonBook(Uri url, _Json item) {
  final meta = _map(item['metadata']);
  final links = _links(url, item['links']);
  final images = <({int width, Uri url})>[];
  for (final image in _objects(item['images'])) {
    final uri = opdsUrl(url, _name(image['href']));
    if (uri != null) {
      images.add((width: _number(image['width']) ?? 0, url: uri));
    }
  }
  images.sort((a, b) => a.width.compareTo(b.width));
  return _publication(
    origin: url,
    id: _name(meta['identifier']),
    title: _name(meta['title']),
    author: _name(meta['author'] ?? meta['contributor']),
    language: _name(meta['language']),
    published: _name(meta['published']),
    summary: _name(meta['description']),
    publisher: _name(meta['publisher']),
    categories: _items(meta['subject'])
        .map(_name)
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList(),
    links: links,
    pageUrls: _pictureOrder(url, item['readingOrder']),
    cover: images.lastOrNull?.url,
    thumbnail: images.firstOrNull?.url,
  );
}

OpdsCatalog _jsonFeed(Uri url, _Json doc) {
  final meta = _map(doc['metadata']);
  final links = _links(url, doc['links']);
  final collection = const [
    'navigation',
    'publications',
    'groups',
  ].any(doc.containsKey);
  final single =
      !collection &&
      meta.isNotEmpty &&
      (doc['readingOrder'] is List ||
          links.any(
            (l) => l.acquisition || l.stream || l.has('borrow') || l.has('buy'),
          ));
  // 例如 Komga 搜索没有匹配时只返回 metadata、start 和 search。
  // 仍需区分空目录与登录失败后服务器给的普通 JSON。
  if (!collection &&
      !single &&
      (meta.isEmpty ||
          !links.any(
            (l) =>
                l.has('start') || l.has('search') || l.has('self') && l.catalog,
          ))) {
    throw _badFeed;
  }
  final sections = <OpdsSection>[];
  void addSection(_Json group, {bool root = false}) {
    final nav = _navigation(_links(url, group['navigation']));
    final books = <OpdsBook>[
      if (single)
        _jsonBook(url, doc)
      else
        for (final item in _objects(group['publications']))
          _jsonBook(url, item),
    ];
    final title = root ? '' : _name(_map(group['metadata'])['title']);
    final more = root ? null : _target(_links(url, group['links']), 'self');
    if (nav.isNotEmpty || books.isNotEmpty || more != null) {
      sections.add(
        OpdsSection(title: title, more: more, navigation: nav, books: books),
      );
    }
  }

  addSection(doc, root: true);
  for (final group in _objects(doc['groups'])) {
    addSection(group);
  }
  final filters = <OpdsFilter>[];
  for (final group in _objects(doc['facets'])) {
    final options = _navigation(_links(url, group['links']));
    if (options.isNotEmpty) {
      filters.add(OpdsFilter(_name(_map(group['metadata'])['title']), options));
    }
  }
  return OpdsCatalog(
    url: url,
    title: _name(meta['title']),
    sections: sections,
    filters: filters,
    next: _target(links, 'next'),
    previous: _target(links, 'previous') ?? _target(links, 'prev'),
    search: _search(links),
    total: _number(meta['numberOfItems']),
  );
}
