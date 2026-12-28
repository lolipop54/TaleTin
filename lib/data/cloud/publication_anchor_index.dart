import '../../domain/models/book_document.dart';
import '../../domain/services/content_session.dart';

/// 同一份正文可以先显示、再收到目录，也可以从正文链接临时增加目标。
/// 只缓存小型位置表。新一批锚点到达时，合并同一段的补算，失败可重试。
class PublicationAnchorIndex {
  final _positions = <int, Map<String, BodyAnchor>>{};
  final _processed = <int, Set<String>>{};
  final _pending = <int, Future<ChapterContent>>{};

  void record(
    int index,
    Set<String> requested,
    Map<String, BodyAnchor> points,
  ) {
    if (requested.isEmpty) return;
    (_processed[index] ??= {}).addAll(requested);
    (_positions[index] ??= {}).addAll(points);
  }

  Future<Map<String, BodyAnchor>> forChapter(
    int index,
    Iterable<String> wanted,
    Future<ChapterContent> Function(int) convert,
  ) async {
    final requested = wanted.toSet();
    while (requested.any((key) => _processed[index]?.contains(key) != true)) {
      final active = _pending[index];
      final work = active ?? (_pending[index] = convert(index));
      try {
        await work;
      } finally {
        if (identical(_pending[index], work)) _pending.remove(index);
      }
      // 目标在切段校正后可能已经属于别段，不能无限重试当前位置。
      if (active == null) break;
    }
    return _positions[index] ?? const {};
  }

  Map<String, Map<String, double?>> fractions(String Function(int) id) => {
    for (final e in _positions.entries)
      id(e.key): {for (final p in e.value.entries) p.key: p.value.fraction},
  };
}
