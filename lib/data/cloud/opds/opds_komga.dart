import '../../../domain/models/opds_catalog.dart';

/// Komga 的 Browse 同时返回一页系列和完整的出版社。全部书籍入口只在
/// 同一书库的 Recommended 里公布，不能拿总库的书单代替某个子库。
Future<OpdsCatalog> komgaCatalog(
  OpdsCatalog data,
  Future<OpdsCatalog> Function(Uri) load, {
  OpdsCatalog? parent,
}) async {
  final url = data.url;
  if (!url.path.contains('/opds/v2/')) return data;
  final nav = data.sections
      .where(
        (s) => s.title.isEmpty && s.more == null && s.navigation.isNotEmpty,
      )
      .firstOrNull;
  if (nav == null) return data;
  final library = nav.navigation
      .where(
        (item) =>
            item.url.origin == url.origin &&
            RegExp(r'/opds/v2/libraries(?:/[^/]+)?$').hasMatch(item.url.path),
      )
      .firstOrNull
      ?.url;
  if (library == null) return data;
  final browse = '${library.path}/browse';
  final overview = url.path == browse;
  if (!overview &&
      url.path != library.path &&
      !url.path.endsWith('/opds/v2/catalog')) {
    return data;
  }

  Uri? booksIn(OpdsCatalog? page) => page?.sections
      .expand((s) => <Uri>[?s.more, for (final link in s.navigation) link.url])
      .where(
        (u) =>
            u.origin == library.origin &&
            u.path == '${library.path}/books/latest',
      )
      .firstOrNull;

  Uri? books;
  // 出版社筛选后的系列不能混入整个书库的书籍。
  if (!overview) {
    books = booksIn(data);
  } else if (url.queryParameters.keys.every(
    (key) =>
        key == 'page' ||
        key == 'size' ||
        library.queryParameters[key] == url.queryParameters[key],
  )) {
    books = booksIn(parent);
    if (books == null) {
      // 从收藏直接打开 Browse 时没有上一级。推荐页不可用仍可浏览系列。
      try {
        books = booksIn(await load(library));
      } on Exception {
        books = null;
      }
    }
  }

  final series = data.sections
      .where((s) => s.title.toLowerCase() == 'series' && s.more == null)
      .firstOrNull;
  return OpdsCatalog(
    url: url,
    title: data.title,
    filters: data.filters,
    search: data.search,
    total: data.total,
    next: data.next,
    previous: data.previous,
    pagedSection: overview ? series?.title : null,
    sections: [
      for (final section in data.sections)
        if (section == nav)
          OpdsSection(
            books: nav.books,
            navigation: [
              if (books != null) OpdsLink('全部书籍', books),
              for (final link in nav.navigation)
                if (link.url != books &&
                    (overview
                        ? link.url.path != browse ||
                              url.queryParameters.containsKey('publisher')
                        : link.url != library))
                  link,
            ],
          )
        else
          section,
    ],
  );
}
