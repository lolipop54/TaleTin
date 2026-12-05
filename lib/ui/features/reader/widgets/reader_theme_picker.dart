import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';
import '../../../core/theme/reading_theme.dart';
import '../../../core/widgets/gt_button.dart';

class ReadingColorPicker extends StatefulWidget {
  const ReadingColorPicker({
    required this.initial,
    required this.title,
    required this.surface,
    required this.ink,
    required this.onChanged,
    required this.onCancel,
    required this.onDone,
    super.key,
  });
  final Color initial, surface, ink;
  final String title;
  final ValueChanged<Color> onChanged;
  final VoidCallback onCancel, onDone;
  @override
  State<ReadingColorPicker> createState() => _ReadingColorPickerState();
}

class _ReadingColorPickerState extends State<ReadingColorPicker> {
  late HSVColor hsv = HSVColor.fromColor(widget.initial);
  late final input = TextEditingController(
    text: hexOf(widget.initial).toUpperCase(),
  );
  bool valid = true;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void drag(HSVColor next) {
    setState(() {
      hsv = next;
      valid = true;
      input.text = hexOf(next.toColor()).toUpperCase();
    });
    widget.onChanged(next.toColor());
  }

  void read(String value) {
    final ok = RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value);
    setState(() {
      valid = ok;
      if (ok) {
        hsv = HSVColor.fromColor(
          Color(0xff000000 | int.parse(value.substring(1), radix: 16)),
        );
      }
    });
    if (ok) widget.onChanged(hsv.toColor());
  }

  @override
  Widget build(BuildContext context) {
    final ink = widget.ink;
    final accent = context.gtColors.actionPrimary,
        error = context.gtColors.danger;
    TextStyle uiText(
      double size,
      Color color, {
      FontWeight weight = FontWeight.normal,
    }) => TextStyle(
      color: color,
      fontSize: size,
      fontWeight: weight,
      height: 1.35,
    );
    Widget labelText(
      String label,
      double size,
      Color color, {
      FontWeight weight = FontWeight.normal,
    }) => Text(label, style: uiText(size, color, weight: weight));
    return Material(
      color: widget.surface,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: labelText(
                      widget.title,
                      17,
                      ink,
                      weight: FontWeight.w600,
                    ),
                  ),
                  SizedBox.square(
                    dimension: 32,
                    child: GtButton.icon(
                      key: const Key('color-close'),
                      tooltip: '关闭调色板',
                      showTooltipOnWindows: false,
                      onPressed: widget.onCancel,
                      icon: Icon(Icons.close, size: 20, color: ink),
                      style: const ButtonStyle(
                        padding: WidgetStatePropertyAll(EdgeInsets.zero),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, box) {
                  const h = 116.0;
                  final w = box.maxWidth;
                  void sv(Offset p) => drag(
                    hsv
                        .withSaturation((p.dx / w).clamp(0, 1))
                        .withValue((1 - p.dy / h).clamp(0, 1)),
                  );
                  return GestureDetector(
                    key: const Key('sv'),
                    behavior: HitTestBehavior.opaque,
                    onPanDown: (e) => sv(e.localPosition),
                    onPanUpdate: (e) => sv(e.localPosition),
                    child: Container(
                      height: h,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        gradient: LinearGradient(
                          colors: [
                            Colors.white,
                            HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
                          ],
                        ),
                      ),
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Colors.transparent, Colors.black],
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: (hsv.saturation * w - 7).clamp(0, w - 14),
                            top: ((1 - hsv.value) * h - 7).clamp(0, h - 14),
                            child: const _Handle(),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, box) {
                  final w = box.maxWidth;
                  void hue(Offset p) =>
                      drag(hsv.withHue((p.dx / w * 359.9).clamp(0, 359.9)));
                  return GestureDetector(
                    key: const Key('hue'),
                    behavior: HitTestBehavior.opaque,
                    onPanDown: (e) => hue(e.localPosition),
                    onPanUpdate: (e) => hue(e.localPosition),
                    child: SizedBox(
                      height: 28,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            height: 13,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              gradient: LinearGradient(
                                colors: [
                                  for (var h = 0; h <= 360; h += 60)
                                    HSVColor.fromAHSV(
                                      1,
                                      h.toDouble(),
                                      1,
                                      1,
                                    ).toColor(),
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            left: (hsv.hue / 360 * w - 7).clamp(0, w - 14),
                            child: const _Handle(),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    width: 43,
                    height: 39,
                    decoration: BoxDecoration(
                      color: hsv.toColor(),
                      border: Border.all(color: ink.withValues(alpha: .24)),
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: TextField(
                        key: const Key('rgb'),
                        controller: input,
                        onChanged: read,
                        style: uiText(15, ink),
                        decoration: InputDecoration(
                          prefixText: 'RGB   ',
                          prefixStyle: uiText(12, ink),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(7),
                            borderSide: BorderSide(
                              color: ink.withValues(alpha: .32),
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(7),
                            borderSide: BorderSide(
                              color: valid ? accent : error,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (!valid)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: labelText('请输入 6 位 RGB 色值，例如 #FFFFFF', 12, error),
                ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const Key('color-done'),
                  style: TextButton.styleFrom(
                    enabledMouseCursor: SystemMouseCursors.click,
                    disabledMouseCursor: SystemMouseCursors.basic,
                  ),
                  onPressed: valid ? widget.onDone : null,
                  child: labelText(
                    '完成',
                    15,
                    valid ? accent : ink.withValues(alpha: .38),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Handle extends StatelessWidget {
  const _Handle();
  @override
  Widget build(BuildContext context) => Container(
    width: 14,
    height: 14,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 2)],
    ),
  );
}
