import 'dart:math' as math;

import '../../../../domain/models/picture_reading.dart';
import '../../../../domain/models/locator.dart';
import 'picture_crop.dart';

typedef PictureBand = ({int page, int top, int bottom, int width, int height});

/// 每页只累计一次高宽比。缩放只改图宽，页间距始终按设置的像素数计算。
class PictureStrip {
  PictureStrip(this.index, this.width, this.gap, {this.reading})
    : revision = index.revision,
      _ratios = [0],
      _slots = [],
      _first = [] {
    for (final (i, page) in index.pages.indexed) {
      _first.add(_slots.length);
      void add(ImageSide? side) {
        final crop = PictureCrop(page.width, side);
        _slots.add((page: i, crop: crop, rows: page.height));
        _ratios.add(_ratios.last + page.height / crop.columns);
      }

      final first = reading?.sideAt(i, scrolling: true);
      add(first);
      if (first != null) add(reading!.last);
    }
  }
  PictureStrip._(
    this.index,
    this.width,
    this.gap,
    this._ratios,
    this._slots,
    this._first,
    this.revision,
    this.reading,
  );

  // 滚动几何按显示顺序，解码、相册、目录仍使用原图序号。
  final PictureReading? reading;
  final List<({int page, PictureCrop crop, int rows})> _slots;
  final int revision;
  bool get outdated => revision != index.revision;
  final List<int> _first;
  int get length => _slots.length;
  int original(int slot) => _slots[slot].page;
  PictureCrop crop(int slot) => _slots[slot].crop;
  int slotFor(int page, [ImageSide? side]) {
    final slot = _first[page];
    final first = crop(slot).side;
    return first != null && side != null && side != first ? slot + 1 : slot;
  }

  final PictureIndex index;
  final double width, gap;
  final List<double> _ratios;
  PictureStrip resized(double width) => PictureStrip._(
    index,
    width,
    gap,
    _ratios,
    _slots,
    _first,
    revision,
    reading,
  );
  double start(int i) => _ratios[i] * width + gap * i;
  double get height => start(length) - gap;

  // 页内按比例换算。落在页间空隙时则保留距离上一页底边的实际距离。
  double remap(double y, PictureStrip target) {
    final p = position(y);
    final extra = p.fraction == 1 ? y - offset(p.page, 1) : 0.0;
    return target.offset(p.page, p.fraction) + extra;
  }

  double pageHeight(int i) => width * _slots[i].rows / crop(i).columns;
  double offset(int i, double fraction) => start(i) + pageHeight(i) * fraction;
  ({int page, double fraction}) position(double y) {
    var first = 0, end = length;
    while (first + 1 < end) {
      final middle = (first + end) ~/ 2;
      if (start(middle) <= y) {
        first = middle;
      } else {
        end = middle;
      }
    }
    return (
      page: first,
      fraction: ((y - start(first)) / pageHeight(first)).clamp(0.0, 1.0),
    );
  }

  // 取该档下限计算像素上限，档内的缩放不会逐像素改变缓存键。
  int rasterWidth(double viewportWidth, double viewportHeight, double density) {
    final scale = width / viewportWidth;
    final level = math.pow(2, (math.log(scale) / math.ln2).ceil()).toDouble();
    final lower = math.max(.25, level / 2);
    final limit = math.sqrt(6000000 * viewportWidth * lower / viewportHeight);
    return math
        .min(viewportWidth * level * density, limit)
        .round()
        .clamp(1, 4096);
  }

  /// 分块边界固定在原图行上，避免每滚动一个像素就重新解码。相邻块共用同一边界。
  Iterable<PictureBand> bands(double from, double to, double ratio) sync* {
    for (var i = position(from).page; i < length && start(i) < to; i++) {
      final ordinal = original(i);
      final part = crop(i);
      final page = (width: part.width, height: _slots[i].rows);
      // 两半共享原图行，画面靠左右裁剪区分。相同的行只需解码一次。
      final w = math.min(
        page.width,
        (width * ratio * part.decodeFactor).round().clamp(1, 8192),
      );
      final scale = w / page.width;
      final projected = page.height * scale;
      final split =
          page.height > 8192 ||
          projected > 4096 ||
          projected * w > 6000000 ||
          page.width * page.height > 16000000;
      final rows = split
          ? math.max(1, math.min(1536, 2000000 ~/ w) * page.width ~/ w)
          : page.height;
      final first = math.max(
        0,
        ((from - start(i)) * part.columns / width).floor() ~/ rows,
      );
      for (
        var top = first * rows;
        top < page.height && start(i) + top * width / part.columns < to;
        top += rows
      ) {
        final bottom = math.min(top + rows, page.height);
        yield (
          page: ordinal,
          top: top,
          bottom: bottom,
          width: w,
          height: math.max(1, ((bottom - top) * scale).round()),
        );
      }
    }
  }
}
