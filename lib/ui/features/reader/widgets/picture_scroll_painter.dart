part of 'picture_scroll_area.dart';

class _BandPainter extends CustomPainter {
  _BandPainter(this.frame, this.placeholder) : super(repaint: frame);
  final Color placeholder;
  final ValueNotifier<List<_Visible>> frame;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..filterQuality = FilterQuality.medium;
    canvas.clipRect(Offset.zero & size);
    for (final tile in frame.value) {
      final image = tile.image;
      if (image == null) {
        final icon = Icons.broken_image_outlined;
        final label = TextPainter(
          text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(
              fontFamily: icon.fontFamily,
              fontSize: 36,
              color: placeholder,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(
          canvas,
          tile.rect.center - Offset(label.width / 2, label.height / 2),
        );
        label.dispose();
      } else {
        canvas.drawImageRect(image, tile.source!, tile.rect, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_BandPainter old) =>
      old.frame != frame || old.placeholder != placeholder;
}

class _Labels extends CustomPainter {
  _Labels(this.info);
  final PageInformation info;
  @override
  void paint(Canvas canvas, Size size) => info.paint(canvas, size);
  @override
  bool shouldRepaint(_Labels old) => true;
}
