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

extension _StripPlacement on PictureScrollAreaState {
  _Visible _place(PictureBand band, _Tile tile, double y, int slot) {
    final strip = _strip!;
    final top = strip.start(slot) - y;
    final crop = strip.crop(slot);
    final scale = strip.width / crop.columns;
    final image = tile.image;
    return (
      image: image,
      source: image == null
          ? null
          : crop.source(Size(image.width.toDouble(), image.height.toDouble())),
      chapterId: tile.content.chapterId,
      rect: Rect.fromLTRB(
        _left,
        top + band.top * scale,
        _left + strip.width,
        top + band.bottom * scale,
      ),
    );
  }

  // 同一条原图分块可以在两处绘制。只向当前帧提交真正露出的部分。
  bool _placeVisible(
    PictureBand band,
    _Tile tile,
    double y,
    Rect view, [
    List<_Visible>? visible,
  ]) {
    final strip = _strip!;
    final start = strip.slotFor(band.page);
    final end = start + (strip.crop(start).side == null ? 1 : 2);
    var shown = false;
    for (var slot = start; slot < end; slot++) {
      final item = _place(band, tile, y, slot);
      if (!item.rect.overlaps(view)) continue;
      shown = true;
      visible?.add(item);
    }
    return shown;
  }
}
