part of 'indexed_chapter_reader.dart';

extension _IndexedTextSections on IndexedChapterReader {
  bool _validTxtStarts(Chapter chapter, List<TxtSectionStart>? starts) {
    final range = index.chapters[chapter.id];
    if (starts == null ||
        starts.isEmpty ||
        range == null ||
        starts.first !=
            (byteOffset: range[0] as int, paragraph: 0, textOffset: 0)) {
      return false;
    }
    var previous = starts.first;
    final end = range[1] as int;
    for (var i = 1; i < starts.length; i++) {
      final start = starts[i];
      if (start.byteOffset <= previous.byteOffset ||
          start.byteOffset >= end ||
          start.paragraph <= previous.paragraph ||
          start.textOffset <
              TxtChapterSections.nextStartAfter(previous.textOffset) ||
          start.textOffset >= chapter.textLength) {
        return false;
      }
      previous = start;
    }
    return true;
  }
}
