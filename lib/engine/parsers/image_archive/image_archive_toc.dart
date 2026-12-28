import 'package:path/path.dart' as p;

import '../../../domain/models/book_document.dart';
import 'comic_info.dart';

/// 同一份 ComicInfo、文件夹和封面规则用于所有已建索引的图片书。
Chapter pictureEntry({
  required String id,
  required int index,
  required String path,
  required ComicInfo info,
  required int? cover,
  required String contentPath,
}) {
  final parent = p.posix.dirname(path);
  return Chapter(
    id: id,
    ordinal: index,
    href: path,
    textLength: 1,
    contentPath: contentPath,
    title:
        info.bookmarks[index] ??
        (index == cover
            ? '封面'
            : parent == '.'
            ? p.posix.basenameWithoutExtension(path)
            : p.posix.basename(parent)),
  );
}

/// 卷和话只用于显示。每个叶子指向这一组的第一张图，实际翻页仍按全书图片序号。
List<TocNode> pictureToc(
  List<Chapter> chapters,
  Map<int, String> bookmarks,
  int? cover,
) {
  final root = _Folder('');
  for (final page in chapters) {
    final parts = page.href!.split('/');
    var folder = root;
    for (final name in parts.take(parts.length - 1)) {
      if (!folder.folders.containsKey(name)) {
        final child = _Folder(name);
        folder.folders[name] = child;
        folder.items.add(child);
      }
      folder = folder.folders[name]!;
    }
    final explicit = bookmarks[page.ordinal];
    final front = page.ordinal == cover;
    if (explicit != null || front || !folder.started) {
      folder.items.add(
        TocNode(
          title:
              explicit ??
              (front
                  ? '封面'
                  : folder == root
                  ? '正文'
                  : folder.name),
          chapterId: page.id,
        ),
      );
    }
    if (!front) folder.started = true;
  }
  var folder = root;
  while (folder.items.length == 1 && folder.items.single is _Folder) {
    folder = folder.items.single as _Folder;
  }
  return folder.nodes();
}

class _Folder {
  _Folder(this.name);
  final String name;
  final folders = <String, _Folder>{};
  final items = <Object>[];
  bool started = false;
  List<TocNode> nodes() => [
    for (final value in items)
      if (value is _Folder)
        if (value.items.length == 1 &&
            value.items.single is TocNode &&
            (value.items.single as TocNode).title == value.name)
          value.items.single as TocNode
        else
          TocNode(title: value.name, children: value.nodes())
      else
        value as TocNode,
  ];
}
