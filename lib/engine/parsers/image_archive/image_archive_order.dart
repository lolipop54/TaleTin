import 'package:path/path.dart' as p;

/// 数字段按有效位数再按字典序比较，超长页码也不会溢出。大小写和零前缀只用于打破平局。
final _parts = RegExp(r'\d+|[^\d/]+|/');
List<String> orderedPictures(Iterable<String> paths) {
  final keys = {
    for (final path in paths)
      path: _parts
          .allMatches(path.toLowerCase())
          .map((m) => m.group(0)!)
          .toList(),
  };
  int compare(String a, String b) {
    final ka = keys[a]!, kb = keys[b]!;
    for (var i = 0; i < ka.length && i < kb.length; i++) {
      var x = ka[i], y = kb[i];
      if (x == y) continue;
      if (_digit(x) && _digit(y)) {
        x = x.replaceFirst(RegExp('^0+'), '');
        y = y.replaceFirst(RegExp('^0+'), '');
        if (x.length != y.length) return x.length.compareTo(y.length);
      }
      final diff = x.compareTo(y);
      if (diff != 0) return diff;
    }
    return ka.length == kb.length
        ? a.compareTo(b)
        : ka.length.compareTo(kb.length);
  }

  return keys.keys.toList()..sort(compare);
}

bool _digit(String s) => s.codeUnitAt(0) >= 48 && s.codeUnitAt(0) <= 57;

bool namedCover(String path) => const {
  'cover',
  'front',
  'frontcover',
  'front_cover',
  '封面',
  '封面图',
}.contains(p.posix.basenameWithoutExtension(path).toLowerCase());
