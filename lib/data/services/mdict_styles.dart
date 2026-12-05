import 'package:csslib/parser.dart' as css;
import 'package:csslib/visitor.dart' as css;
import 'package:html/dom.dart';

// Apply local stylesheet selectors while the original dictionary tag names and
// ancestors still exist. The Flutter renderer consumes these inline declarations.
void applyMdictStyles(Document doc, List<String> sheets) {
  final collected =
      <
        Element,
        List<({int ids, int classes, int tags, int order, String text})>
      >{};
  var order = 0;
  for (final sheet in sheets) {
    for (final rule in css.parse(sheet).topLevels.whereType<css.RuleSet>()) {
      final declarations = rule.declarationGroup.declarations
          .whereType<css.Declaration>()
          .map((d) => d.span.text)
          .where((s) => !s.toLowerCase().contains('url('))
          .join(';');
      for (final selector
          in rule.selectorGroup?.selectors ?? <css.Selector>[]) {
        final text = selector.span?.text;
        if (text == null) continue;
        final weight = (
          ids: RegExp('#').allMatches(text).length,
          classes: RegExp(r'[.:\[]').allMatches(text).length,
          tags: RegExp(r'(?:^|[ >+~])[a-zA-Z]').allMatches(text).length,
          order: order++,
          text: declarations,
        );
        try {
          for (final el in doc.querySelectorAll(text)) {
            (collected[el] ??= []).add(weight);
          }
        } on FormatException {
          continue;
        } on UnimplementedError {
          continue;
        }
      }
    }
  }
  for (final el in doc.querySelectorAll('*')) {
    final styles = collected[el] ?? [];
    styles.sort((a, b) {
      if (a.ids != b.ids) return a.ids.compareTo(b.ids);
      if (a.classes != b.classes) return a.classes.compareTo(b.classes);
      if (a.tags != b.tags) return a.tags.compareTo(b.tags);
      return a.order.compareTo(b.order);
    });
    final original = el.attributes['style'] ?? '';
    if (styles.isNotEmpty || original.isNotEmpty) {
      el.attributes['style'] = [
        ...styles.map((s) => s.text),
        ...original.split(';').where((d) => !d.toLowerCase().contains('url(')),
      ].join(';');
    }
  }
}
