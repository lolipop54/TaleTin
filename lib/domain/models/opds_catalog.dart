import 'book.dart';

/// 一页书目可以同时有导航、独立书籍和几组推荐。保留服务端的分组及顺序。
class OpdsCatalog {
  const OpdsCatalog({
    required this.url,
    required this.title,
    required this.sections,
    this.filters = const [],
    this.next,
    this.previous,
    this.search,
    this.total,
    this.pagedSection,
  });

  final Uri url;
  final String title;
  final List<OpdsSection> sections;
  final List<OpdsFilter> filters;
  final Uri? next, previous;
  final OpdsSearch? search;
  final int? total;

  /// 仅这一组随目录的 next 翻页。其他组（如出版社）在每页完整重复。
  final String? pagedSection;
  Iterable<OpdsBook> get books => sections.expand((s) => s.books);
}

class OpdsSection {
  const OpdsSection({
    this.title = '',
    this.more,
    this.navigation = const [],
    this.books = const [],
  });
  final String title;
  final Uri? more;
  final List<OpdsLink> navigation;
  final List<OpdsBook> books;
}

class OpdsLink {
  const OpdsLink(
    this.title,
    this.url, {
    this.count,
    this.active = false,
    this.thumbnail,
    this.author = '',
  });
  final String title;
  final Uri url;
  final String author;
  final Uri? thumbnail;
  final int? count;
  final bool active;
}

class OpdsFilter {
  const OpdsFilter(this.title, this.options);
  final String title;
  final List<OpdsLink> options;
}

/// 1.x 通常要先取 OpenSearch 描述文档，2.0 通常直接给出地址模板。
class OpdsSearch {
  const OpdsSearch(
    this.base,
    this.href, {
    this.description = false,
    this.fields = const [],
  });
  final Uri base;
  final String href;
  final bool description;
  final List<String> fields;
}

class OpdsFile {
  const OpdsFile({
    required this.url,
    required this.format,
    this.mediaType = '',
    this.title = '',
    this.size,
    this.pages,
    this.pageUrls,
  });
  final Uri url;
  final BookFormat format;
  final String mediaType;
  final String title;
  final int? size;
  // 逐页读取和整包下载是两个不同的入口，不能把第一页当作 CBZ 下载。
  final int? pages;
  // PSE 共用一个页号模板，Divina 则按清单顺序给出每一页的地址。
  final List<Uri>? pageUrls;
  bool get streaming => pages != null;
}

class OpdsBook {
  const OpdsBook({
    required this.origin,
    required this.identifier,
    required this.title,
    this.author = '',
    this.summary = '',
    this.language = '',
    this.publisher = '',
    this.published = '',
    this.categories = const [],
    this.files = const [],
    this.untyped = const [],
    this.cover,
    this.thumbnail,
    this.detail,
  });

  final Uri origin;
  final String identifier,
      title,
      author,
      summary,
      language,
      publisher,
      published;
  final List<String> categories;
  final List<OpdsFile> files;
  final List<Uri> untyped;
  final Uri? cover, thumbnail, detail;
}
