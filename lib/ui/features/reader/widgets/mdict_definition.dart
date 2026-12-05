import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../../data/services/mdict_article.dart';
import '../../../core/widgets/gt_button.dart';

class MdictDefinition extends StatelessWidget {
  const MdictDefinition(this.article, this.base, {super.key});
  final MdictArticle article;
  final TextStyle base;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => HtmlWidget(
      article.html,
      buildAsync: false,
      textStyle: base,
      onTapUrl: (_) => true,
      customWidgetBuilder: (node) {
        if (node.localName != 'dict-image') return null;
        final attrs = node.attributes;
        final key = attrs['data-key'];
        final bytes = article.images[key];
        final alt = attrs['alt'] ?? '';
        if (bytes == null) {
          return InlineCustomWidget(
            child: Text(alt.isEmpty ? '〔图片缺失〕' : '〔$alt〕', style: base),
          );
        }
        final size = article.sizes[key];
        final markers = [
          attrs['class'],
          attrs['data-original'],
          alt,
        ].whereType<String>().join(' ');
        final inline =
            article.hasText &&
            ((size != null && math.max(size.width, size.height) <= 48) ||
                RegExp(
                  r'gaiji|glyph|字形|外字',
                  caseSensitive: false,
                ).hasMatch(markers) ||
                RegExp(r'(?:height|width)\s*:\s*1(?:\.0)?em')
                    .hasMatch(attrs['style'] ?? '') ||
                (double.tryParse(attrs['height'] ?? '') ?? 1000) <= 28);
        void enlarge() => showDialog<void>(
          context: context,
          useSafeArea: false,
          builder: (ctx) => Dialog.fullscreen(
            backgroundColor: Colors.black,
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    minScale: 1,
                    maxScale: 12,
                    child: Center(
                      child: _picture(
                        bytes,
                        article.svgImages.contains(key),
                        double.infinity,
                        double.infinity,
                        alt,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: MediaQuery.paddingOf(ctx).top + 8,
                  right: 12,
                  child: GtButton.icon(
                    tooltip: '关闭图片',
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ),
              ],
            ),
          ),
        );
        final scan =
            article.hasText &&
            !inline &&
            RegExp(
              r'原书页|原書頁|扫描|掃描|scan|(?:^|[/_ -])page',
              caseSensitive: false,
            ).hasMatch(markers);
        if (scan) {
          return GtButton.label(
            onPressed: enlarge,
            icon: const Icon(Icons.image_outlined, size: 18),
            label: const Text('原书页'),
          );
        }
        final em = MediaQuery.textScalerOf(context).scale(base.fontSize ?? 15);
        final maxW = math.max(1.0, constraints.maxWidth - 4);
        final ratio = size == null || size.height <= 0
            ? 1.0
            : size.width / size.height;
        final w = inline
            ? math.min(maxW, em * ratio)
            : math.min(maxW, size?.width ?? maxW);
        final h = inline ? em : math.min(w / ratio, 240.0);
        final picture = GestureDetector(
          onTap: enlarge,
          child: _picture(bytes, article.svgImages.contains(key), w, h, alt),
        );
        return inline
            ? InlineCustomWidget(
                alignment: PlaceholderAlignment.middle,
                child: picture,
              )
            : picture;
      },
    ),
  );
}

Widget _picture(Uint8List bytes, bool svg, double w, double h, String alt) =>
    svg
    ? SvgPicture.memory(
        bytes,
        width: w,
        height: h,
        fit: BoxFit.contain,
        semanticsLabel: alt,
      )
    : Image.memory(
        bytes,
        width: w,
        height: h,
        fit: BoxFit.contain,
        semanticLabel: alt,
        errorBuilder: (_, _, _) => Text(alt.isEmpty ? '〔图片无法显示〕' : '〔$alt〕'),
      );
