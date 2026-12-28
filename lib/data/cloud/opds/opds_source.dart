import 'dart:convert';

import '../../../domain/models/book.dart';
import '../../../domain/models/opds_catalog.dart';
import '../remote_file.dart';
import 'opds_client.dart';
import 'opds_repository.dart';
import 'opds_urls.dart';

String opdsBookKey(OpdsBook book) {
  final id = book.identifier.trim();
  final uri = Uri.tryParse(id);
  if (id.isNotEmpty) {
    return cloudKey(uri != null && webAddress(uri) ? stableUrl(uri) : id);
  }
  final link =
      book.detail ?? book.files.firstOrNull?.url ?? book.untyped.firstOrNull;
  if (link == null) throw const CloudError('书目缺少书籍标识和文件地址');
  return cloudKey(stableUrl(link));
}

/// 书架和下载共用同一选择。摘要里不放目录页、标题、令牌或临时文件版本。
/// 同格式多个入口优先用版本名区分，版本名缺失或相同时用去除签名的链接。
String opdsPath(OpdsBook book, OpdsFile file) {
  final peers = book.files.where(
    (f) => f.format == file.format && f.streaming == file.streaming,
  );
  String? variant;
  if (peers.length > 1) {
    variant =
        file.title.isNotEmpty &&
            peers.where((f) => f.title == file.title).length == 1
        ? file.title
        : stableUrl(file.url);
  }
  final digest = cloudKey(
    jsonEncode([opdsBookKey(book), file.format.code, file.streaming, variant]),
  );
  return 'opds/$digest.${file.format.code}';
}

/// 仅在用户当前操作期间持有解析出的地址。目录项没有可靠的文件版本，
/// 在服务器实际确认区间及版本前，不能用目录的 updated 时间复用缓存。
class OpdsEntry extends RemoteEntry {
  OpdsEntry(
    this.bookInfo,
    this.file, {
    int? size,
    super.etag,
    super.modified,
    this.checked = false,
    String? savedPath,
  }) : super(
         savedPath ?? opdsPath(bookInfo, file),
         directory: file.streaming,
         size: checked ? size : size ?? file.size,
       );
  final OpdsBook bookInfo;
  final OpdsFile file;
  final bool checked;

  @override
  String get name {
    final title = bookInfo.title
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    final suffix = '.${file.format.code}';
    if (title.toLowerCase().endsWith(suffix) && title.length > suffix.length) {
      return title;
    }
    return '${title.isEmpty ? '未命名' : title}$suffix';
  }
}

/// 持久化的只有取回原书所需的定位信息。由 CloudStore 在本机加密，不能
/// 长期保存签名下载地址。列表滚动到下一页后，原来的用户选择仍然独立有效。
class OpdsSource {
  const OpdsSource(
    this.key,
    this.origin,
    this.detail,
    this.path,
    this.permanent,
    this.mediaType,
    this.pageCount,
  );
  factory OpdsSource.from(OpdsEntry entry) {
    final book = entry.bookInfo;
    final target = entry.file.url;
    return OpdsSource(
      opdsBookKey(book),
      book.origin,
      book.detail,
      entry.path,
      // 无详情的传统书库，动态“最近添加”会把旧条目挤出第一页。
      // 保留同站、固定路径且不含查询串的原件或 PSE 模板。Divina 的
      // 每页签名可能变化，继续从详情清单获取，不存一大组临时地址。
      !target.hasQuery &&
              entry.file.pageUrls == null &&
              target.origin == book.origin.origin
          ? target
          : null,
      entry.file.mediaType,
      entry.file.pages,
    );
  }
  final String key, path, mediaType;
  final int? pageCount;
  final Uri origin;
  final Uri? detail, permanent;

  Map<String, dynamic> toJson() => {
    'key': key,
    'feed': origin.toString(),
    if (detail != null) 'detail': detail.toString(),
    if (permanent != null) 'file': permanent.toString(),
    if (permanent != null && mediaType.isNotEmpty) 'type': mediaType,
    if (permanent != null && pageCount != null) 'pages': pageCount,
  };

  factory OpdsSource.restore(String path, Map<String, dynamic> data) {
    Uri? address(String field) =>
        data[field] == null ? null : opdsRoot(data[field]);
    return OpdsSource(
      data['key'] as String,
      address('feed')!,
      address('detail'),
      path,
      address('file'),
      data['type'] as String? ?? '',
      data['pages'] as int?,
    );
  }

  Future<OpdsEntry> resolve(OpdsRepository repo) async {
    // 优先获取独立详情，没有独立条目时只查原页和相邻分页，不在开书时扫描全库。
    final visited = <Uri>{};
    final pages = <Uri>[?detail, origin];
    for (var i = 0; i < pages.length; i++) {
      final url = pages[i];
      if (!visited.add(url)) continue;
      final OpdsCatalog page;
      try {
        page = await repo.load(url);
      } on CloudError catch (error) {
        if (error is OpdsStatus &&
            (error.code == 404 || error.code == 410) &&
            permanent != null) {
          continue;
        }
        if (url == detail && url != origin) continue;
        rethrow;
      }
      if (url == origin) {
        if (page.next != null) pages.add(page.next!);
        if (page.previous != null) pages.add(page.previous!);
      }
      for (final book in page.books) {
        if (book.identifier.isEmpty &&
            book.detail == null &&
            book.files.isEmpty &&
            book.untyped.isEmpty) {
          continue;
        }
        if (opdsBookKey(book) != key) continue;
        final full = await repo.details(book);
        for (final candidate in full.files) {
          if (opdsPath(full, candidate) == path) {
            return OpdsEntry(full, candidate);
          }
        }
        // 有些详情只列逐页阅读或简介，原件仍由书目页提供。
        if (url == detail && url != origin) continue;
        throw const CloudError('书库已不再提供原来的文件格式，请重新选择');
      }
    }
    final format = BookFormat.fromCode(path.split('.').last);
    if (permanent != null && format != null) {
      final file = OpdsFile(
        url: permanent!,
        format: format,
        mediaType: mediaType,
        pages: pageCount,
      );
      return OpdsEntry(
        OpdsBook(origin: origin, identifier: key, title: '', files: [file]),
        file,
        savedPath: path,
      );
    }
    throw const CloudError('未找到原来的书籍，请在书库中重新选择');
  }
}
