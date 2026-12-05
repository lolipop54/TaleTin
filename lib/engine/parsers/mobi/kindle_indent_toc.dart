import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../epub/epub_archive.dart';
import '../epub/epub_package.dart';
import '../epub/html_anchor_index.dart';

typedef _Target = (String path, String fragment);
typedef _Entry = ({String title, _Target target, int depth});

final _splitSuffix = RegExp(r'-s\d{5}(?=\.html$)');
final _spaces = RegExp(r'\s+');
final _part = RegExp(r'^第[一二三四五六七八九十百零〇两\d]+部分(?:\s|[:：、]|$)');
final _chapter = RegExp(r'^第[一二三四五六七八九十百零〇两\d]+章');
const _tocTitles = {'目录', '总目录', 'tableofcontents', 'contents'};

String _key(String title) => title.replaceAll(_spaces, '').toLowerCase();

/// KF7 的 guide 带有真正的目录页。Kindle 常用多重 blockquote 表达缩进，
/// NCX 则可能平铺同一批标题，甚至没有任何条目。
List<RawTocEntry>? kindleIndentToc(
  EpubArchive archive,
  EpubPackage package,
  List<RawTocEntry> navigation, {
  Map<String, String>? navigationDocuments,
}) {
  if (!archive.legacyMobi || navigation.any((e) => e.children.isNotEmpty)) {
    return null;
  }
  final paths = package.spine.map((e) => e.entryPath).toList(growable: false);
  if (paths.isEmpty) return null;
  final first = paths.first;
  Document read(String path) {
    final source = navigationDocuments?[path] ?? archive.readText(path);
    navigationDocuments?[path] = source;
    return html.parse(source);
  }

  final firstDoc = read(first);
  final guides = firstDoc.querySelectorAll('guide reference[type="toc"][href]');
  if (guides.length != 1) return null;
  final target = _target(first, guides.single.attributes['href']!);
  if (target == null) return null;
  final (path, fragment) = target;
  final at = paths.indexOf(path);
  if (at < 0) return null;
  final original = path.replaceFirst(_splitSuffix, '');
  Iterable<(String, Document)> pages() sync* {
    for (
      var i = at;
      i < paths.length && paths[i].replaceFirst(_splitSuffix, '') == original;
      i++
    ) {
      yield (paths[i], paths[i] == first ? firstDoc : read(paths[i]));
    }
  }

  final links = _readLinks(pages(), fragment);
  if (links == null || !links.any((e) => e.depth > 0)) return null;

  // 有目录时用有序的标题和落点共同核对，特别是不同册中的同名序言。
  if (navigation.isNotEmpty &&
      (links.length != navigation.length ||
          links.indexed.any((item) {
            final (i, link) = item;
            final nav = navigation[i];
            return link.target != (nav.href, nav.fragment) ||
                _key(link.title) != _key(nav.title);
          }))) {
    return null;
  }

  final spine = paths.toSet();
  final anchors = <String, HtmlAnchorIndex>{};
  bool exists(_Target target) {
    final (path, fragment) = target;
    return spine.contains(path) &&
        (archive.mobiSplitContainsAnchor(path, fragment) ??
            anchors
                    .putIfAbsent(
                      path,
                      () => _anchors(
                        path == first
                            ? firstDoc
                            : html.parse(archive.readText(path)),
                      ),
                    )
                    .find(fragment) !=
                null);
  }

  if (!links.every((link) => exists(link.target))) return null;
  final roots = <_Node>[];
  final parents = <_Node>[];
  for (final link in links) {
    while (parents.isNotEmpty && parents.last.link.depth >= link.depth) {
      parents.removeLast();
    }
    final node = _Node(link);
    (parents.lastOrNull?.children ?? roots).add(node);
    parents.add(node);
  }
  _groupNumberedParts(roots);

  // 有的合集另有一页总目录。只有它与细目录的册标题及目标逐项相同，
  // 才把它保留为可跳转的总目录，避免把普通的「目录」字样当成卷首。
  if (navigation.isEmpty) {
    final heading = firstDoc
        .querySelectorAll('p,h1,h2,h3')
        .where((e) => _key(e.text) == '总目录')
        .firstOrNull;
    final previous = heading?.previousElementSibling;
    if (previous != null && previous.id.isNotEmpty) {
      final volumes = _readLinks([(first, firstDoc)], previous.id);
      if (volumes != null &&
          volumes.length == roots.length &&
          volumes.indexed.every((item) {
            final (i, volume) = item;
            final root = roots[i].link;
            return root.target == volume.target &&
                _key(root.title) == _key(volume.title);
          })) {
        return [
          RawTocEntry(
            title: heading!.text.trim(),
            href: first,
            fragment: previous.id,
            children: roots.map((node) => node.toEntry()).toList(),
          ),
        ];
      }
    }
  }
  return roots.map((node) => node.toEntry()).toList();
}

_Target? _target(String path, String href) {
  final uri = Uri.tryParse(href);
  if (uri == null || !uri.hasFragment || uri.fragment.isEmpty) return null;
  final hash = href.indexOf('#');
  final entry = hash == 0
      ? path
      : resolveEntryPath(path, href.substring(0, hash));
  return entry == null ? null : (entry, uri.fragment);
}

HtmlAnchorIndex _anchors(Document doc) =>
    HtmlAnchorIndex(doc.querySelectorAll('[id],a[name]'));

List<_Entry>? _readLinks(Iterable<(String, Document)> pages, String fragment) {
  final links = <_Entry>[];
  var started = false, closed = false, invalid = false;
  for (final (path, document) in pages) {
    final start = started ? null : _anchors(document).find(fragment);
    if (!started && start == null) return null;
    void visit(Node node, int depth) {
      if (closed || invalid) return;
      if (identical(node, start)) started = true;
      if (node is Text && started) {
        final text = _key(node.text);
        if (text.isNotEmpty &&
            (links.isNotEmpty || !_tocTitles.contains(text))) {
          invalid = true;
        }
      }
      if (node is Element) {
        if (node.localName == 'guide') return;
        if (started && node.localName == 'mbp:pagebreak') {
          closed = true;
          return;
        }
        final href = node.localName == 'a' ? node.attributes['href'] : null;
        if (started && href != null) {
          final target = _target(path, href);
          final title = node.text.replaceAll(_spaces, ' ').trim();
          if (target == null || title.isEmpty) {
            invalid = true;
          } else {
            links.add((title: title, target: target, depth: depth));
          }
          return;
        }
        if (node.localName == 'blockquote') depth++;
      }
      for (final child in node.nodes) {
        visit(child, depth);
      }
    }

    final body = document.body;
    if (body == null) return null;
    visit(body, 0);
    if (invalid) return null;
    if (closed) break;
  }
  return links;
}

class _Node {
  _Node(this.link);
  final _Entry link;
  final children = <_Node>[];

  RawTocEntry toEntry() => RawTocEntry(
    title: link.title,
    href: link.target.$1,
    fragment: link.target.$2,
    children: children.map((child) => child.toEntry()).toList(),
  );
}

void _groupNumberedParts(List<_Node> roots) {
  // 某些转换器给「第…部分」和「第…章」同一层缩进，其下的小节仍有
  // 层级。只在至少两组明确的部分→章节顺序都吻合时补这一级。
  final parts = [
    for (final (i, node) in roots.indexed)
      if (_part.hasMatch(node.link.title)) i,
  ];
  if (parts.length < 2 ||
      parts.any(
        (i) =>
            i + 1 >= roots.length ||
            !_chapter.hasMatch(roots[i + 1].link.title),
      )) {
    return;
  }
  for (final i in parts.reversed) {
    var end = i + 1;
    while (end < roots.length && _chapter.hasMatch(roots[end].link.title)) {
      end++;
    }
    roots[i].children.addAll(roots.getRange(i + 1, end));
    roots.removeRange(i + 1, end);
  }
}
