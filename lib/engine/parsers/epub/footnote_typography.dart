import 'package:direct_read_rust/direct_read_rust.dart';
import 'package:html/dom.dart' as dom;

import '../../styles/computed_style_json.dart';
import '../../styles/style_box_value.dart';
import 'footnote_content.dart';
import 'style_references.dart';

typedef FootnoteEnvironment = ({
  double width,
  double height,
  int fontSize,
  bool dark,
});
typedef FootnoteFontRange = ({
  int start,
  int end,
  List<String>? families,
  int? weight,
  bool? italic,
});
typedef StyledFootnote = ({
  String? text,
  bool backLink,
  String? backHref,
  List<FootnoteFontRange> ranges,
  List<Object?> faces,
});

/// Resolve the CSS of the same elements that supplied the note text, including
/// hidden notes and styles inherited through the original chapter's DOM.
StyledFootnote readStyledFootnote(
  String html,
  String entry,
  String fragment,
  String? numberedNote,
  FootnoteEnvironment environment,
  String? Function(String) readCss,
) {
  String? backHref;
  var ranges = <FootnoteFontRange>[];
  List<Object?> faces = const [];
  final note = footnoteContent(
    html,
    fragment,
    numberedNote: numberedNote,
    onNumberedBacklink: (href) => backHref = href,
    onTextSource: (document, sources) {
      final tags = <Map<String, Object>>[];
      for (final element in document.querySelectorAll('link[href],style')) {
        final inline = element.localName == 'style';
        if (!inline) {
          final rel = (element.attributes['rel'] ?? '').toLowerCase().split(
            RegExp(r'\s+'),
          );
          if (!rel.contains('stylesheet') ||
              rel.contains('alternate') ||
              element.attributes.containsKey('disabled')) {
            continue;
          }
        }
        tags.add({
          'inline': inline,
          'value': inline ? element.text : element.attributes['href']!,
          'media': element.attributes['media'] ?? '',
        });
      }
      final css = resolvePublicationCssSources(
        entry,
        tags,
        styleTextResolver: readCss,
      );
      // The CSS engine uses the same compact DOM records for conditional chapter
      // styles. Use this DOM's numbering so text runs never match by their text.
      final ids = <dom.Element, int>{
        for (final range in sources) range.element: 0,
      };
      final nodes = <List<Object?>>[];
      void add(dom.Node node, int? parent) {
        final id = nodes.length;
        final element = node is dom.Element ? node : null;
        if (element != null && ids.containsKey(element)) ids[element] = id;
        final text = node is dom.Text ? node.text : '';
        nodes.add([
          id,
          parent,
          element?.localName,
          element?.namespaceUri,
          [
            for (final attr in node.attributes.entries)
              if (attr.key case final dom.AttributeName name)
                [name.name, name.namespace, attr.value]
              else
                [attr.key.toString(), '', attr.value],
          ],
          text.isNotEmpty,
          node is dom.Comment,
          if (text.isNotEmpty && text.trim().isEmpty) true,
        ]);
        for (final child in node.nodes) {
          add(child, id);
        }
      }

      add(document, null);
      final native = NativeHtml('');
      try {
        final computed = native.convert({
          'styleProgram': {
            'nodes': nodes,
            'documentPath': entry,
            'unifiedCss': true,
            'cssSources': css.sources,
            'cssFiles': css.files,
          },
          'cssEnvironment': {
            'width': environment.width,
            'height': environment.height,
            'fontSize': environment.fontSize,
            'dark': environment.dark,
          },
        });
        if (computed['cssError'] case final String error) {
          throw FormatException(error);
        }
        faces = computed['fontFaces'] as List<Object?>? ?? const [];
        ranges = [
          for (final range in sources)
            _fontRange(
              range.start,
              range.end,
              computed['${ids[range.element]}'],
            ),
        ];
      } finally {
        native.close();
      }
    },
  );
  return (
    text: note.text,
    backLink: note.backLink,
    backHref: backHref,
    ranges: ranges,
    faces: faces,
  );
}

FootnoteFontRange _fontRange(int start, int end, Object? json) {
  final text = computedStyleFromJson(json).text;
  return (
    start: start,
    end: end,
    families: text.fontFamilies,
    weight: text.fontWeight?.value,
    italic: switch (text.fontStyle) {
      FontStyleSpecValue.italic || FontStyleSpecValue.oblique => true,
      FontStyleSpecValue.normal => false,
      null => null,
    },
  );
}
