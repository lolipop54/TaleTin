part of 'opds_parser.dart';

// 兼容使用 Atom 默认命名空间和显式前缀的书库。只看直接子节点，
// 详情内嵌的 XHTML 链接不能变成下载、翻页或搜索地址。
extension _Atom on XmlElement {
  Iterable<XmlElement> all(String tag) =>
      childElements.where((e) => e.name.local == tag);
  String fieldText(String tag) => all(tag).firstOrNull?.innerText.trim() ?? '';
  String attr(String name) =>
      attributes.where((a) => a.name.local == name).firstOrNull?.value.trim() ??
      '';
  Uri base(Uri parent) => opdsUrl(parent, getAttribute('xml:base')) ?? parent;

  List<_Link> links(Uri parent) {
    final items = <_Link>[];
    for (final el in all('link')) {
      final href = el.attr('href');
      if (href.isEmpty) continue;
      final rels = _rels(el.attr('rel'));
      final mime = el.attr('type');
      final url = el.base(parent);
      // 早期 Atom 书库还会使用 enclosure 直接给出原件。
      if (rels.contains('enclosure')) rels.add('acquisition');
      items.add(
        _Link(
          url,
          href,
          rels,
          type: mime,
          title: el.attr('title'),
          length: _number(el.attr('length')),
          count: _number(el.attr('count')),
          pages: _number(el.attr('count')),
          facet: el.attr('facetGroup'),
          active: const {'true', '1'}.contains(el.attr('activeFacet')),
          indirect: el.all('indirectAcquisition').isNotEmpty,
        ),
      );
    }
    return items;
  }

  String get authors => all('author')
      .map(
        (e) => e.fieldText('name').isNotEmpty
            ? e.fieldText('name')
            : e.innerText.trim(),
      )
      .where((s) => s.isNotEmpty)
      .toSet()
      .join('、');
}

OpdsCatalog _atomFeed(Uri url, XmlElement root) {
  final single = root.name.local == 'entry';
  if (!single && root.name.local != 'feed') throw _badFeed;
  final base = root.base(url);
  final links = single ? <_Link>[] : root.links(base);
  final facets = <String, List<OpdsLink>>{};
  for (final link in links) {
    if (link.has('http://opds-spec.org/facet') &&
        link.url != null &&
        link.title.isNotEmpty) {
      (facets[link.facet.isEmpty ? '筛选' : link.facet] ??= []).add(
        OpdsLink(link.title, link.url!, active: link.active, count: link.count),
      );
    }
  }
  final navigation = <OpdsLink>[];
  final books = <OpdsBook>[];
  final groups = <Uri, ({String title, List<OpdsBook> books})>{};
  final inherited = root.authors;
  for (final item in single ? [root] : root.all('entry')) {
    final title = item.fieldText('title');
    final entryLinks = item.links(single ? base : item.base(base));
    final isBook =
        single ||
        entryLinks.any(
          (l) =>
              l.acquisition ||
              l.stream ||
              l.detail ||
              l.rels.any(
                (r) => r.startsWith('http://opds-spec.org/acquisition/'),
              ),
        );
    if (!isBook) {
      final feeds = entryLinks.where(
        (l) => l.url != null && l.catalog && !l.has('self'),
      );
      final nav =
          feeds.where((l) => l.has('subsection')).firstOrNull ??
          feeds.firstOrNull ??
          entryLinks
              .where(
                (l) =>
                    l.url != null &&
                    l.mime != 'text/html' &&
                    (l.has('subsection') || l.mime.isEmpty && l.rels.isEmpty),
              )
              .firstOrNull;
      if (nav != null) {
        final count = nav.count ?? _number(item.fieldText('total'));
        navigation.add(
          OpdsLink(
            title.isEmpty ? nav.title : title,
            nav.url!,
            count: count,
            author: item.authors,
            thumbnail:
                entryLinks.where((e) => e.thumbnail).firstOrNull?.url ??
                entryLinks.where((e) => e.cover).firstOrNull?.url,
          ),
        );
      }
      continue;
    }
    final content =
        item.all('content').firstOrNull ?? item.all('summary').firstOrNull;
    final summary = content?.childElements.isNotEmpty == true
        ? content!.innerXml
        : content?.innerText.trim() ?? '';
    final book = _publication(
      origin: url,
      id: item.fieldText('id').isEmpty
          ? item.fieldText('identifier')
          : item.fieldText('id'),
      title: title,
      links: entryLinks,
      author: item.authors.isEmpty ? inherited : item.authors,
      summary: summary,
      publisher: item.fieldText('publisher'),
      published: item.fieldText('published').isEmpty
          ? item.fieldText('issued')
          : item.fieldText('published'),
      language: item.fieldText('language'),
      categories: {
        for (final el in item.all('category'))
          el.attr('label').isEmpty ? el.attr('term') : el.attr('label'),
        for (final el in item.all('subject')) el.innerText.trim(),
      }.where((s) => s.isNotEmpty).toList(),
    );
    final group = entryLinks
        .where((l) => l.has('http://opds-spec.org/group') && l.url != null)
        .firstOrNull;
    if (group == null) {
      books.add(book);
    } else {
      (groups[group.url!] ??= (
        title: group.title,
        books: <OpdsBook>[],
      )).books.add(book);
    }
  }
  return OpdsCatalog(
    url: url,
    title: root.fieldText('title'),
    sections: [
      if (navigation.isNotEmpty || books.isNotEmpty)
        OpdsSection(navigation: navigation, books: books),
      for (final entry in groups.entries)
        OpdsSection(
          title: entry.value.title,
          more: entry.key,
          books: entry.value.books,
        ),
    ],
    filters: [
      for (final entry in facets.entries) OpdsFilter(entry.key, entry.value),
    ],
    search: _search(links),
    next: _target(links, 'next'),
    previous: _target(links, 'previous') ?? _target(links, 'prev'),
    total: _number(root.fieldText('totalResults')),
  );
}
