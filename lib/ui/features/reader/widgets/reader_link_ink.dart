import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../../../domain/models/book_document.dart';
import '../../../../engine/layout/measured_block.dart';
import '../../../../engine/styles/chapter_styler.dart';
import '../../../../engine/styles/style_table.dart';

/// 当前阅读会话的链接颜色只改变绘制，不触发分页或改动文字位置。
class ReaderLinkInk extends ChangeNotifier {
  static final _books = <String, ReaderLinkInk>{};
  static final _tableColors = Expando<({bool interactive, bool useTextInk})>();
  static ReaderLinkInk forBook(String id) =>
      _books.putIfAbsent(id, ReaderLinkInk.new);
  static int revisionOf(String id) => _books[id]?.revision ?? 0;
  static void closeBook(String id) => _books.remove(id);
  static LinkAppearance? appearance(String id, ChapterContent content) {
    final table = ChapterStyler.layoutTableOf(content);
    final colors = _tableColors[table] ??= (
      interactive: table.records.any(
        (s) =>
            s.text.activeInk != null ||
            s.text.visitedInk != null ||
            s.text.activeDefaultInk != null ||
            s.text.visitedDefaultInk != null,
      ),
      useTextInk: table.records.any((s) => s.text.usesReaderTextInk),
    );
    if (!colors.interactive && !colors.useTextInk) return null;
    final state = forBook(id);
    if (colors.interactive) state.hasAuthorColors = true;
    return LinkAppearance(state, table);
  }

  bool hasAuthorColors = false;
  final visited = <String>{};
  String? pressed;
  int revision = 0;

  void press(String? href) {
    if (pressed == href) return;
    pressed = href;
    revision++;
    notifyListeners();
  }

  void visit(String href) {
    if (visited.add(href)) {
      revision++;
      notifyListeners();
    }
  }
}

class LinkAppearance {
  const LinkAppearance(this.state, this.table);
  final ReaderLinkInk state;
  final StyleTable table;
  static final _hasLinks = Expando<bool>();
  static final _paintBlocks = Expando<({Object key, MeasuredBlock block})>();

  /// 共用绘制入口补默认色，换纸面或链接状态时不重新测量正文。
  static MeasuredBlock forPaint(
    MeasuredBlock block, {
    required Color linkInk,
    required Color textInk,
    LinkAppearance? appearance,
  }) {
    if (!(_hasLinks[block] ??= block.runs.any((run) => run.link != null))) {
      return block;
    }
    final key = (
      linkInk,
      textInk,
      appearance?.table,
      appearance?.state,
      appearance?.state.revision,
    );
    final previous = _paintBlocks[block];
    if (previous != null && previous.key == key) return previous.block;
    final resolved = _resolve(block, appearance, linkInk, textInk);
    _paintBlocks[block] = (key: key, block: resolved);
    return resolved;
  }

  MeasuredBlock resolve(MeasuredBlock block) =>
      _resolve(block, this, null, null);

  static MeasuredBlock _resolve(
    MeasuredBlock block,
    LinkAppearance? appearance,
    Color? linkInk,
    Color? textInk,
  ) {
    final state = appearance?.state;
    List<TextStyle>? colors;
    for (var i = 0; i < block.runs.length; i++) {
      final run = block.runs[i], href = run.link;
      if (href == null) continue;
      final style = appearance?.table[run.styleId ?? 0].text;
      final original = block.runStyles[i];
      Color? color;
      if (style != null && state != null) {
        if (state.pressed == href) {
          color = style.activeInk == null
              ? _defaultInk(style.activeDefaultInk, linkInk, textInk)
              : Color(style.activeInk!.argb);
        }
        if (color == null && state.visited.contains(href)) {
          color = style.visitedInk == null
              ? _defaultInk(style.visitedDefaultInk, linkInk, textInk)
              : Color(style.visitedInk!.argb);
        }
      }
      color ??=
          original.color ??
          (style?.usesReaderTextInk == true ? textInk : linkInk);
      if (color == null || color == original.color) continue;
      colors ??= List.of(block.runStyles);
      colors[i] = original.copyWith(color: color);
    }
    return colors == null
        ? block
        : block.withBoxEdges(
            first: block.boxFirst,
            last: block.boxLast,
            paintStyles: colors,
          );
  }

  static Color? _defaultInk(
    bool? usesTextInk,
    Color? linkInk,
    Color? textInk,
  ) => switch (usesTextInk) {
    true => textInk,
    false => linkInk,
    null => null,
  };
}

/// 使用实际链接命中范围。开始拖动、松手、取消触摸都会撤下按压色。
class ReaderLinkPress extends StatefulWidget {
  const ReaderLinkPress({
    super.key,
    required this.bookId,
    required this.hit,
    required this.child,
  });
  final String bookId;
  final String? Function(Offset) hit;
  final Widget child;
  @override
  State<ReaderLinkPress> createState() => _ReaderLinkPressState();
}

class _ReaderLinkPressState extends State<ReaderLinkPress> {
  int? pointer;
  Offset origin = Offset.zero;
  ReaderLinkInk? state;
  void release() {
    state?.press(null);
    state = null;
    pointer = null;
  }

  @override
  void dispose() {
    release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) {
      if (pointer != null ||
          e.buttons != kPrimaryButton ||
          ReaderLinkInk._books[widget.bookId]?.hasAuthorColors != true) {
        return;
      }
      final href = widget.hit(e.localPosition);
      if (href == null) return;
      pointer = e.pointer;
      origin = e.localPosition;
      state = ReaderLinkInk.forBook(widget.bookId)..press(href);
    },
    onPointerMove: (e) {
      if (e.pointer == pointer &&
          (e.localPosition - origin).distance > kTouchSlop) {
        release();
      }
    },
    onPointerUp: (e) {
      if (e.pointer == pointer) release();
    },
    onPointerCancel: (e) {
      if (e.pointer == pointer) release();
    },
    child: widget.child,
  );
}
