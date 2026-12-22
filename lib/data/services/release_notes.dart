import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;

import 'github_releases.dart';

/// 只把 GitHub 截图转换成 Markdown，不交给浏览器执行 HTML。
class ReleaseNotes {
  ReleaseNotes(String source) {
    text = source
        .replaceAll('\r', '')
        .replaceAllMapped(
          RegExp(
            r'^(?:\*\*)?(夸克网盘|百度网盘)(?:\*\*)?\n(https://[^\s]+)\n提取码[：:]\s*(\w+)',
            multiLine: true,
          ),
          (m) => '[${m[1]}](${m[2]})　提取码 ${m[3]}',
        )
        .replaceAllMapped(
          RegExp(r'^(新增|调整|优化|修复)$', multiLine: true),
          (m) => '### ${m[1]}',
        )
        .replaceAllMapped(RegExp(r'<img\b[^>]*>', caseSensitive: false), (m) {
          final element = html.parseFragment(m[0]!).querySelector('img');
          final src = Uri.tryParse(element?.attributes['src'] ?? '');
          if (element == null || src == null || !trustedImage(src)) return '';
          final width = int.tryParse(element.attributes['width'] ?? '') ?? 0;
          final height = int.tryParse(element.attributes['height'] ?? '') ?? 0;
          if (width > 0 && height > 0) ratios[src] = width / height;
          final alt = (element.attributes['alt'] ?? '').replaceAll(
            RegExp(r'[\[\]\n]'),
            '',
          );
          return '\n\n![$alt]($src)\n\n';
        });
  }
  late final String text;
  final ratios = <Uri, double>{};

  Iterable<Uri> get images => _images(
    md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parse(text),
  );

  Iterable<Uri> _images(List<md.Node> nodes) sync* {
    for (final element in nodes.whereType<md.Element>()) {
      if (element.tag == 'img') {
        final uri = Uri.tryParse(element.attributes['src'] ?? '');
        if (uri != null && trustedImage(uri)) yield uri;
      }
      yield* _images(element.children ?? const []);
    }
  }
}
