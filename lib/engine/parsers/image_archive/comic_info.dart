import 'package:xml/xml.dart';

import '../../normalization/text_decoding.dart';
import 'image_archive_entries.dart';

/// 元数据完全可选。越界页码、重复标记、损坏的 XML 不改变图片的阅读顺序。
class ComicInfo {
  String title = '', author = '';
  bool rtl = false;
  int? cover;
  final spreads = <int>{};
  final bookmarks = <int, String>{};

  static ComicInfo read(ImageArchiveEntries zip) {
    final info = ComicInfo();
    final path = zip.metadata;
    if (path == null) return info;
    try {
      return parse(
        decodeTextBytes(zip.read(path, limit: 1024 * 1024)),
        zip.images.length,
      );
    } catch (_) {
      return info;
    }
  }

  static ComicInfo parse(String source, int imageCount) {
    final info = ComicInfo();
    try {
      if (source.contains('<!DOCTYPE')) return info;
      final root = XmlDocument.parse(source).rootElement;
      if (root.name.local != 'ComicInfo') return info;
      String field(String name) =>
          root.getElement(name)?.innerText.trim() ?? '';
      info.title = field('Title');
      info.author = field('Writer');
      if (info.author.isEmpty) info.author = field('Penciller');
      info.rtl = field('Manga') == 'YesAndRightToLeft';
      final pages = root.getElement('Pages');
      if (pages != null) {
        for (final page in pages.findElements('Page')) {
          final index = int.tryParse(page.getAttribute('Image') ?? '');
          if (index == null || index < 0 || index >= imageCount) {
            continue;
          }
          if (page.getAttribute('Type') == 'FrontCover') info.cover ??= index;
          if (const {
            'true',
            '1',
          }.contains(page.getAttribute('DoublePage')?.toLowerCase())) {
            info.spreads.add(index);
          }
          final title = page.getAttribute('Bookmark')?.trim() ?? '';
          if (title.isNotEmpty) info.bookmarks[index] = title;
        }
      }
    } catch (_) {
      return ComicInfo();
    }
    return info;
  }
}
