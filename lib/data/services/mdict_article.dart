import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:direct_read_rust/mdict.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';
import 'package:path/path.dart' as p;

import 'dictionary_library.dart';
import 'mdict_styles.dart';

class MdictArticle {
  MdictArticle(this.html, this.images, this.fonts, this.hasText);
  final String html;
  final Map<String, Uint8List> images, fonts;
  final bool hasText;
  final sizes = <String, ui.Size>{};
  final svgImages = <String>{};
  Future<void> prepareImages() async {
    for (final image in images.entries) {
      final head = utf8.decode(
        image.value.take(1024).toList(),
        allowMalformed: true,
      );
      if (head.contains('<svg')) {
        svgImages.add(image.key);
        final match = RegExp(
          "viewBox\\s*=\\s*['\"]\\s*[-.\\d]+[ ,]+[-.\\d]+[ ,]+([.\\d]+)[ ,]+([.\\d]+)",
        ).firstMatch(head);
        if (match != null) {
          sizes[image.key] = ui.Size(
            double.parse(match[1]!),
            double.parse(match[2]!),
          );
        }
        continue;
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(image.value);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          sizes[image.key] = ui.Size(
            descriptor.width.toDouble(),
            descriptor.height.toDouble(),
          );
        } finally {
          descriptor.dispose();
        }
      } on Exception {
        /* A corrupt image keeps its local fallback. */
      } finally {
        buffer.dispose();
      }
    }
  }
}

// Only dictionary-owned bytes can reach the renderer. MDD often stores keys
// with a leading backslash even when the HTML uses a relative URL.
String? _relative(String value, [String relativeTo = '']) {
  var reference = value.trim().replaceAll('\\', '/');
  // 旧版 MDict 把包内资源写作 file://hanyu.bmp。这里只解析词典内的键。
  if (reference.toLowerCase().startsWith('file://')) {
    reference = reference.substring(7).replaceFirst(RegExp(r'^/+'), '');
    relativeTo = '';
  }
  final decoded = Uri.tryParse(reference);
  if (decoded == null || decoded.hasScheme || decoded.hasAuthority) return null;
  final path = p.posix
      .normalize(p.posix.join(relativeTo, decoded.pathSegments.join('/')))
      .replaceFirst(RegExp(r'^/+'), '');
  if (path.isEmpty ||
      path == '.' ||
      p.posix.split(path).contains('..') ||
      path.contains(':') ||
      path.contains('\\')) {
    return null;
  }
  return path;
}

Future<List<({String word, MdictArticle article})>> readMdictArticles(
  ({DictionarySource source, String term}) request,
) async {
  try {
    return await _readArticles(request.source, request.term);
  } finally {
    readMdict(request.source.directory!, 'finishResources');
  }
}

Future<List<({String word, MdictArticle article})>> _readArticles(
  DictionarySource source,
  String term,
) async {
  final record = jsonDecode(
    utf8.decode(
      readMdict(
        source.mdx,
        'lookup',
        term,
        p.join(source.directory!, 'keys.index'),
      ),
    ),
  ) as Map;
  final rows = record['rows'] as List;
  if (rows.isEmpty) return [];
  final dir = Directory(source.directory!);
  final attachments = Directory(p.join(dir.path, 'attachments'));
  final roots = await attachments.exists()
      ? (await attachments
              .list(followLinks: false)
              .where((f) => f is Directory)
              .cast<Directory>()
              .toList()
          ..sort((a, b) => b.path.compareTo(a.path)))
      : <Directory>[];
  roots.add(dir);
  final archives = [
    for (final root in roots)
      ...await root
          .list(followLinks: false)
          .where(
            (f) => f is File && p.extension(f.path).toLowerCase() == '.mdd',
          )
          .toList(),
  ];
  archives.sort(
    (a, b) => a.path.length.compareTo(b.path.length) != 0
        ? a.path.length.compareTo(b.path.length)
        : a.path.compareTo(b.path),
  );
  final cache = <String, Uint8List?>{};
  Future<Uint8List?> resource(String ref, [String base = '']) async {
    if (ref.startsWith('data:image/')) {
      try {
        return UriData.parse(ref).contentAsBytes();
      } on FormatException {
        return null;
      }
    }
    final key = _relative(ref, base);
    if (key == null) return null;
    if (cache.containsKey(key)) return cache[key];
    for (final root in roots) {
      for (final name in {key, p.posix.basename(key)}) {
        final local = File(
          p.joinAll([root.path, 'resources', ...p.posix.split(name)]),
        );
        if (await local.exists()) return cache[key] = await local.readAsBytes();
      }
    }
    for (final archive in archives) {
      try {
        final bytes = readMdict(
          archive.path,
          'resource',
          '\\${key.replaceAll('/', '\\')}',
        );
        if (bytes.isNotEmpty) return cache[key] = bytes;
      } on FormatException {
        continue;
      }
    }
    return cache[key] = null;
  }

  final output = <({String word, MdictArticle article})>[];
  final styleLines = (record['styles'] as String? ?? '').trim().split(
    RegExp(r'\r?\n'),
  );
  final styles = <String, (String, String)>{
    for (var i = 0; i + 2 < styleLines.length; i += 3)
      styleLines[i].trim(): (styleLines[i + 1], styleLines[i + 2]),
  };
  for (final row in rows) {
    var markup = row['html'] as String;
    if (styles.isNotEmpty) {
      var end = '';
      markup =
          markup.replaceAllMapped(RegExp(r'\x60(\d+)\x60'), (m) {
            final next = styles[m[1]];
            final start = end + (next?.$1 ?? '');
            end = next?.$2 ?? '';
            return start;
          }) +
          end;
    }
    final doc = parse(markup);
    final images = <String, Uint8List>{}, fonts = <String, Uint8List>{};
    final css = <String>[];
    for (final tag in doc.querySelectorAll(
      'script,iframe,object,embed,audio,video,base,source,track',
    )) {
      tag.remove();
    }
    Future<void> addCss(String sheet, String base) async {
      final faces = RegExp(
        r'@font-face\s*\{([^}]+)\}',
        caseSensitive: false,
      ).allMatches(sheet);
      for (final match in faces) {
        final face = match[1]!;
        final family = RegExp(
          "font-family\\s*:\\s*['\"]?([^;'\"}]+)",
          caseSensitive: false,
        ).firstMatch(face)?[1]?.trim();
        final url = RegExp(
          "url\\(\\s*['\"]?([^)'\" ]+)",
          caseSensitive: false,
        ).firstMatch(face)?[1];
        if (family == null || url == null) continue;
        final font = await resource(url, base);
        if (font == null) continue;
        final alias = '${source.id}-$family';
        fonts[alias] = font;
        sheet = sheet.replaceAll(family, alias);
      }
      css.add(sheet);
    }

    for (final node in doc.querySelectorAll('style,link')) {
      if (node.localName == 'style') {
        await addCss(node.text, '');
      } else {
        final href = node.attributes['href'] ?? '';
        if (href.toLowerCase().endsWith('.css')) {
          final bytes = await resource(href);
          if (bytes != null) {
            await addCss(
              utf8.decode(bytes, allowMalformed: true),
              p.posix.dirname(_relative(href) ?? ''),
            );
          }
        }
      }
      node.remove();
    }
    applyMdictStyles(doc, css);
    for (final img in doc.querySelectorAll('img')) {
      final bytes = await resource(img.attributes['src'] ?? '');
      final key = 'img-${images.length}';
      // Replace the network-capable tag with our local renderer.
      final tag = Element.tag('dict-image')..attributes.addAll(img.attributes);
      tag.attributes['data-original'] = tag.attributes.remove('src') ?? '';
      if (bytes != null) {
        images[key] = bytes;
        tag.attributes['data-key'] = key;
      }
      img.replaceWith(tag);
    }
    final text = doc.body?.text.trim() ?? '';
    final hasText = text.isNotEmpty && text != (row['word'] as String).trim();

    output.add((
      word: row['word'] as String,
      article: MdictArticle(doc.body?.innerHtml ?? '', images, fonts, hasText),
    ));
  }
  return output;
}
