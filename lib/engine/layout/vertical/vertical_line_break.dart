import 'package:characters/characters.dart';

import '../text_flow_rules.dart';
import 'vertical_typesetting.dart' show joinsVerticalNumber;

// 仅竖排在共用标点表外再检查西文括号和省略号。
const _open = '${TextFlowRules.opening}([{';
const _close = '${TextFlowRules.closing})]}…';

const _jaSmall = 'ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶー々ヽヾゝゞ・';

bool joinsNonBreakingSpace(String left, String right) =>
    left.endsWith('\u00a0') || right.startsWith('\u00a0');

int verticalColumnEnd(
  List<String> text,
  int from,
  int fitted, {
  String Function(int)? languageAt,
}) {
  if (fitted >= text.length) return text.length;
  var index = fitted;
  while (index > from + 1) {
    // 普通空格在自动换列处不占位，不能让它挡住真正要检查的开闭标点。
    var last = index - 1;
    while (last > from && text[last] == ' ') {
      last--;
    }
    var next = index;
    while (next < text.length && text[next] == ' ') {
      next++;
    }
    if (last == from || next == text.length || text[next] == '\n') break;
    final left = text[last].characters.last;
    final right = text[next].characters.first;
    final language = languageAt?.call(next) ?? 'zh';
    final regional =
        language.startsWith('ja') && _jaSmall.contains(right) ||
        language.startsWith('ko') && '.,:;!?'.contains(right);
    if (!regional &&
        !joinsNonBreakingSpace(left, right) &&
        (last + 1 != next || !joinsVerticalNumber(text[last], text[next])) &&
        !_open.contains(left) &&
        !_close.contains(right) &&
        !(left == '—' && right == '—')) {
      break;
    }
    index = last;
  }
  return index;
}
