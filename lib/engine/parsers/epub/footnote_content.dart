import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../../domain/models/footnote_markers.dart';
import 'epub_archive.dart';
import 'html_anchor_index.dart';

typedef FootnoteTextSource = void Function(
  dom.Document document,
  List<({int start, int end, dom.Element element})> ranges,
);

final _noteSpace = RegExp(r'\s+');

/// 从原书章节 HTML 里取出锚点处的脚注文字。
///
/// 去掉返回正文的链接（`↩`、`返回` 之类）以及脚本样式；空白折叠成单个空格。
/// 找不到锚点或内容为空时返回 null。
String? footnoteTextFromHtml(
  String html,
  String fragment, {
  int maxChars = 4000,
}) => footnoteContent(html, fragment, maxChars: maxChars).text;

/// 脚注锚点的内容：[text] 是脚注文字，[backLink] 表示这个锚点其实是正文里的
/// 引用标记（从注释点回来时就会命中它），应当按普通书内跳转处理。
({String? text, bool backLink}) footnoteContent(
  String html,
  String fragment, {
  int maxChars = 4000,
  String? numberedNote,
  void Function(String)? onNumberedBacklink,
  FootnoteTextSource? onTextSource,
}) {
  if (fragment.isEmpty) return (text: null, backLink: false);
  final document = html_parser.parse(html);
  final target = HtmlAnchorIndex(document.querySelectorAll('[id],a[name]'))
      .find(fragment);
  if (target == null) return (text: null, backLink: false);
  var element = target;
  // MOBI/KF7 经常把空锚点放在注释段前面，或放在段首编号旁边。
  // 不能把空 a 的整个 body 当注释，也不能读到下一条注释。
  if (element.text.trim().isEmpty) {
    var wrapper = element;
    while (wrapper.parent != null &&
        _noteMarkerWrappers.contains(wrapper.parent!.localName) &&
        (wrapper.parent!.text.trim().isEmpty ||
            noteMarkerKey(wrapper.parent!.text) != null)) {
      wrapper = wrapper.parent!;
    }
    final parent = wrapper.parent;
    if (wrapper.text.trim().isNotEmpty) {
      // 空锚点与同一上标编号并列时，先取得编号包装，再判断正文回链。
      element = wrapper;
    } else if (parent != null && _noteParagraphs.contains(parent.localName)) {
      final before = _textBefore(parent, wrapper);
      if (before.isNotEmpty &&
          !(onlyNoteOpeningBrackets(before) &&
              startsWithNoteMarker(parent.text))) {
        return (text: null, backLink: true);
      }
      element = parent;
    } else {
      dom.Node? next = _nextSibling(wrapper);
      while (next != null &&
          (next is dom.Text && next.text.trim().isEmpty ||
              next is dom.Element &&
                  !next.attributes.containsKey('id') &&
                  !next.attributes.containsKey('name') &&
                  (next.localName == 'br' ||
                      // KF7 常在空锚点和注释之间插入空白 p；只跨无内容的
                      // 留白，不跨另一个锚点或图片，也不跳过真实正文。
                      next.localName == 'p' &&
                          next.querySelector(
                                '[id], [name], img, svg, hr, a[href]',
                              ) ==
                              null ||
                      _noteMarkerWrappers.contains(next.localName)) &&
                  next.text.trim().isEmpty)) {
        next = _nextSibling(next);
      }
      if (next is! dom.Element ||
          !_noteParagraphs.contains(next.localName) ||
          !_startsWithNoteMarker(next)) {
        // 有效锚点也可能落在正文图片或没有编号的普通正文段前。
        // 注释回链必须能回到这些位置；不把该正文当成脚注弹出。
        return (
          text: null,
          backLink:
              next is dom.Element &&
              _noteParagraphs.contains(next.localName) &&
              (next.text.trim().isNotEmpty ||
                  next.querySelector('img,svg') != null),
        );
      }
      element = next;
    }
  }
  // 注释段开头的编号常常本身就是一个链接：
  // `<p class="fnContent"><a id="zs1" href="#zhu1">[1]</a> 脚注正文</p>`。
  // 它和正文里的引用标记长得一样，区别是它位于注释段开头、后面跟着脚注正文；
  // 这种情况要用父段落当脚注内容，不能当成“返回正文”。
  dom.Element? markerAnchor;
  final raw = element.text.trim();
  if (raw.length <= 10) {
    // 明确的footnote/endnote容器也可能使用※等非数字编号，不依赖字形猜方向。
    final marker =
        noteMarkerKey(raw) ??
        (_noteMarkerWrappers.contains(element.localName) &&
                _inSemanticNote(element)
            ? raw
            : null);
    if (marker != null) {
      // MOBI 常把锚点放在 small/span 上，外面还有 sup 等行内包装。
      // 先跨过只含同一编号的包装，才能根据真正的正文/注释段落判断方向；
      // 不能把只有编号的 sup 当成注释段，取空内容后报“没有找到”。
      while (element.parent != null) {
        final parent = element.parent!;
        if (!_noteMarkerWrappers.contains(parent.localName) ||
            (noteMarkerKey(parent.text) ?? parent.text.trim()) != marker) {
          break;
        }
        element = parent;
      }
      final parent = element.parent;
      if (parent == null) return (text: null, backLink: true);
      final before = _textBefore(parent, element);
      final hint =
          '${parent.attributes['class'] ?? ''} '
                  '${parent.attributes['id'] ?? ''}'
              .toLowerCase();
      // 标记在段首，或前面只有“注：”这类很短的前缀，才按注释内容处理；
      // 正文里句子中间的引用标记（前面已有正文）仍然按“返回正文”处理。
      final noteLike =
          before.isEmpty ||
          // 编号链接的括号可能放在链接外：[<a id="n">6</a>]注释。
          (onlyNoteOpeningBrackets(before) &&
              startsWithNoteMarker(parent.text)) ||
          (before.length <= 4 && _noteContainerHint.hasMatch(hint));
      if (!noteLike) return (text: null, backLink: true);
      markerAnchor = element;
      element = parent;
    } else if (element.localName == 'a') {
      // 正文里的引用标记很短（`[1]`、返回箭头），注释内容通常不止这几个字
      return (text: null, backLink: true);
    }
  }
  if (numberedNote != null && !_inSemanticNote(element)) {
    final back = _leadingNoteLink(element);
    final href = back?.attributes['href'];
    // 「注20」「〔一〕」也可能是普通链接。没有同号的段首回链时沿用普通跳转。
    if (back == null ||
        href == null ||
        noteMarkerKey(back.text) != numberedNote) {
      return (text: null, backLink: true);
    }
    onNumberedBacklink?.call(href);
  }
  final buffer = StringBuffer();
  final source = onTextSource == null ? null : <(int, dom.Element)>[];
  void walk(dom.Node node) {
    if (identical(node, markerAnchor)) return;
    if (node is dom.Text) {
      if (source != null && node.text.isNotEmpty) {
        source.add((buffer.length, node.parent!));
      }
      buffer.write(node.text);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (tag == 'script' || tag == 'style') return;
    if (tag == 'a' && _isBackLink(node)) return;
    for (final child in node.nodes) {
      walk(child);
    }
    if (_noteParagraphs.contains(tag)) buffer.write(' ');
  }

  walk(element);
  final rawText = buffer.toString();
  final normalized = rawText.replaceAll(_noteSpace, ' ').trim();
  var text = normalized;
  if (markerAnchor != null) {
    // 编号链接已被跳过，同时去掉留在外面的空括号。
    text = text.replaceFirst(RegExp(r'^[\[（(【〔\s]*[\]）)】〕]+\s*'), '');
  }
  // 常见脚注以序号开头（“[1] ……”），气泡里不需要重复
  text = stripLeadingBracketedNoteMarker(text);
  if (text.isEmpty) return (text: null, backLink: false);
  final start = normalized.length - text.length;
  final truncated = text.length > maxChars;
  if (truncated) text = '${text.substring(0, maxChars)}…';
  if (source != null) {
    onTextSource!(
      document,
      _noteTextRanges(
        rawText,
        source,
        start,
        text.length - (truncated ? 1 : 0),
      ),
    );
  }
  return (text: text, backLink: false);
}

/// 某个节点之前的纯文字；用来判断脚注编号是不是位于注释段落开头。
String _textBefore(dom.Element parent, dom.Node child) {
  final buffer = StringBuffer();
  for (final node in parent.nodes) {
    if (identical(node, child)) break;
    buffer.write(node.text);
  }
  return buffer.toString().trim();
}

/// 注释容器常见的 class／id 关键字。只在编号前有“注：”这类短前缀时参考，
/// 不靠它单独判断，避免把正文里带 `note` 字样的普通段落误当成脚注。
final RegExp _noteContainerHint = RegExp(
  r'fn|footnote|endnote|note|annotation|comment',
  caseSensitive: false,
);

bool _inSemanticNote(dom.Element element) {
  for (dom.Element? p = element; p != null; p = p.parent) {
    final types = (p.attributes['epub:type'] ?? '').split(RegExp(r'\s+'));
    final roles = (p.attributes['role'] ?? '').split(RegExp(r'\s+'));
    if (types.any(const {'footnote', 'endnote'}.contains) ||
        roles.any(const {'doc-footnote', 'doc-endnote'}.contains)) {
      return true;
    }
  }
  return false;
}

const _noteParagraphs = {'p', 'li', 'dd', 'aside'};

dom.Node? _nextSibling(dom.Node node) {
  final siblings = node.parentNode?.nodes;
  if (siblings == null) return null;
  final index = siblings.indexOf(node) + 1;
  return index < siblings.length ? siblings[index] : null;
}

bool _startsWithNoteMarker(dom.Element element) {
  if ((element.attributes['epub:type'] ?? '').contains('footnote') ||
      (element.attributes['role'] ?? '').contains('doc-footnote')) {
    return true;
  }
  final link = _leadingNoteLink(element);
  return (link != null && numberedChineseNoteKey(link.text) != null) ||
      startsWithNoteMarker(element.text);
}

dom.Element? _leadingNoteLink(dom.Element paragraph) {
  final link = paragraph.querySelector('a[href]');
  if (link == null) return null;
  for (var node = link; node != paragraph;) {
    final parent = node.parent!;
    final before = _textBefore(parent, node);
    if (before.isNotEmpty && !onlyNoteOpeningBrackets(before)) return null;
    node = parent;
  }
  return link;
}

const _noteMarkerWrappers = {
  'a',
  'span',
  'sup',
  'sub',
  'small',
  'b',
  'strong',
  'i',
  'em',
  'u',
  'font',
  's',
};

/// 返回正文的链接：文字是箭头／数字／“返回”之类的短标记。
bool _isBackLink(dom.Element anchor) {
  final text = anchor.text.trim();
  if (text.isEmpty) return true;
  if (noteMarkerKey(text) != null) return true;
  if (text.length <= 3 && RegExp(r'^[↩⏎↑⇧\^\d\s]+$').hasMatch(text)) {
    return true;
  }
  return const {'返回', '回', '返回正文', '查看正文'}.contains(text);
}

(String, String)? numberedNoteTarget(String path, String href) {
  final hash = href.indexOf('#');
  if (hash < 0 || hash == href.length - 1) return null;
  final entry = hash == 0
      ? path
      : resolveEntryPath(path, href.substring(0, hash));
  final fragment = Uri.tryParse(href)?.fragment;
  return entry == null || fragment == null ? null : (entry, fragment);
}

/// 检查注释回链确实回到同号引用，而且引用指向本次点击的注释。
bool numberedNoteReferenceMatches(
  String html,
  String referencePath,
  String referenceId,
  String numberedNote,
  String notePath,
  String noteId,
) {
  final document = html_parser.parse(html);
  var reference = HtmlAnchorIndex(document.querySelectorAll('[id],a[name]'))
      .find(referenceId);
  while (reference != null &&
      _noteMarkerWrappers.contains(reference.localName)) {
    final direct = reference.attributes['href'];
    final anchor = direct == null
        ? reference.querySelector('a[href]')
        : reference;
    if (anchor != null &&
        noteMarkerKey(anchor.text) == numberedNote &&
        numberedNoteTarget(referencePath, anchor.attributes['href']!) ==
            (notePath, noteId)) {
      return true;
    }
    reference = reference.parent;
  }
  return false;
}

/// Map visible UTF-16 ranges back to their owning element after whitespace and
/// the leading note number have been removed.
List<({int start, int end, dom.Element element})> _noteTextRanges(
  String text,
  List<(int, dom.Element)> source,
  int from,
  int length,
) {
  final ranges = <({int start, int end, dom.Element element})>[];
  final words = RegExp(r'\S+').allMatches(text);
  var position = 0, index = 0;
  for (final word in words) {
    final last = position + word.end - word.start;
    while (index + 1 < source.length && source[index + 1].$1 <= word.start) {
      index++;
    }
    for (var offset = word.start; offset < word.end;) {
      final next = index + 1 < source.length && source[index + 1].$1 < word.end
          ? source[index + 1].$1
          : word.end;
      final start = (position + offset - word.start - from).clamp(0, length);
      final end = (position + next - word.start - from).clamp(0, length);
      if (start < end) {
        final element = source[index].$2;
        if (ranges.isNotEmpty && identical(ranges.last.element, element)) {
          ranges[ranges.length - 1] = (
            start: ranges.last.start,
            end: end,
            element: element,
          );
        } else {
          ranges.add((start: start, end: end, element: element));
        }
      }
      offset = next;
      if (offset < word.end) index++;
    }
    if (last >= from + length) break;
    position = last + 1; // Each gap collapses to one space.
  }
  return ranges;
}
