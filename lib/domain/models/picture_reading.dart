import 'dart:async';

import 'locator.dart';
import 'source_content_index.dart';

enum PictureSplit { off, auto, all }

enum PictureDirection { book, left, right }

enum PictureFit { contain, cover }

/// 图片书单独保存的偏好，不让漫画右起、封面配对影响普通电子书。
class PictureOptions {
  const PictureOptions({
    this.direction = PictureDirection.book,
    this.fit = PictureFit.contain,
    this.singleCover = true,
    this.offset = false,
    this.detectWide = true,
    this.spread = true,
    this.split = PictureSplit.off,
    this.splitScroll = false,
    this.gap = 0,
  });
  final PictureDirection direction;
  final PictureFit fit;
  final bool singleCover, offset, detectWide, spread;
  final PictureSplit split;
  final bool splitScroll;
  final double gap;
  PictureOptions copyWith({
    PictureDirection? direction,
    PictureFit? fit,
    bool? singleCover,
    bool? offset,
    bool? detectWide,
    bool? spread,
    PictureSplit? split,
    bool? splitScroll,
    double? gap,
  }) => PictureOptions(
    direction: direction ?? this.direction,
    fit: fit ?? this.fit,
    singleCover: singleCover ?? this.singleCover,
    offset: offset ?? this.offset,
    detectWide: detectWide ?? this.detectWide,
    spread: spread ?? this.spread,
    split: split ?? this.split,
    splitScroll: splitScroll ?? this.splitScroll,
    gap: gap ?? this.gap,
  );
  Map<String, Object?> toJson() => {
    'direction': direction.name,
    'fit': fit.name,
    'singleCover': singleCover,
    'offset': offset,
    'detectWide': detectWide,
    'spread': spread,
    'split': split.name,
    'splitScroll': splitScroll,
    'gap': gap,
  };
  factory PictureOptions.fromJson(Map<String, Object?> raw) => PictureOptions(
    direction:
        PictureDirection.values
            .where((v) => v.name == raw['direction'])
            .firstOrNull ??
        PictureDirection.book,
    fit: raw['fit'] == 'cover' ? PictureFit.cover : PictureFit.contain,
    singleCover: raw['singleCover'] != false,
    offset: raw['offset'] == true,
    detectWide: raw['detectWide'] != false,
    spread: raw['spread'] != false,
    split:
        PictureSplit.values.where((v) => v.name == raw['split']).firstOrNull ??
        PictureSplit.off,
    splitScroll: raw['splitScroll'] == true,
    gap: raw['gap'] is num ? (raw['gap'] as num).toDouble().clamp(0, 32) : 0,
  );
}

typedef PicturePage = ({
  String id,
  int width,
  int height,
  bool doublePage,
  bool damaged,
});

/// 只保留尺寸与页序，缩略图、滚动、单双页在同一本书中共享。定位无需向前逐章读图。
class PictureIndex {
  PictureIndex(this.pages, {this.rtl = false, this.cover = 0})
    : byId = {for (final (i, p) in pages.indexed) p.id: i};
  final List<PicturePage> pages;

  // 尺寸补齐时，滚动布局按此版本整体更新，
  // 不能把上一版的页宽和这一版的原图行数混在一起。
  // 原始像素尚未到达的页可以先显示预览。完整索引默认没有待补内容。
  final pendingOriginal = <int>{};
  bool get incomplete => pendingOriginal.isNotEmpty;
  final _upgraded = StreamController<int>.broadcast();
  Stream<int> get upgraded => _upgraded.stream;
  void originalReady(int index) {
    pendingOriginal.remove(index);
    _upgraded.add(index);
  }

  void close() => _upgraded.close();
  int _revision = 0;
  int _pairRevision = 0;
  int get revision => _revision;
  void updatePage(int i, PicturePage value) {
    final previous = pages[i];
    if (previous == value) return;
    assert(previous.id == value.id);
    // 预览和原图一般只是像素数不同。仅横图判定变化时才重算双页顺序。
    if (previous.doublePage != value.doublePage ||
        _wide(previous) != _wide(value)) {
      _pairRevision++;
    }
    pages[i] = value;
    _revision++;
  }

  final Map<String, int> byId;
  final bool rtl;
  final int cover;
  // 有些图片头可读，但解码像素时才发现损坏。只在本次打开期间记住。
  final failed = <int>{};
  factory PictureIndex.fromSource(SourceContentIndex source) {
    final coverPath = source.coverEntries?.firstOrNull;
    var cover = 0;
    final pages = <PicturePage>[];
    for (final entry in source.chapters.entries) {
      final data = entry.value;
      if (data[0] == coverPath) cover = pages.length;
      pages.add((
        id: entry.key,
        width: data[1] as int,
        height: data[2] as int,
        doublePage: data[3] == 1,
        damaged: data[3] == -1,
      ));
    }
    return PictureIndex(pages, rtl: source.archiveRtl, cover: cover);
  }
}

bool _wide(PicturePage page) => page.width > page.height * 1.15;

class PictureReading {
  PictureReading(this.index, this.options);
  final PictureIndex index;
  final PictureOptions options;
  bool get rtl => switch (options.direction) {
    PictureDirection.book => index.rtl,
    PictureDirection.left => false,
    PictureDirection.right => true,
  };
  ImageSide get first => rtl ? ImageSide.right : ImageSide.left;
  ImageSide get last => rtl ? ImageSide.left : ImageSide.right;

  bool splits(int i, {bool scrolling = false, bool spread = false}) {
    if (options.split == PictureSplit.off ||
        spread ||
        (scrolling && !options.splitScroll)) {
      return false;
    }
    final page = index.pages[i];
    final w = page.width, h = page.height;
    if (page.damaged || index.failed.contains(i) || w <= h) return false;
    if (options.split == PictureSplit.all) return true;
    // 横屏配对仍用原来的阈值。拆页要排除常见的横向封套与狭长广告。
    return i != index.cover &&
        (page.doublePage || (12 * h <= 10 * w && 10 * w <= 17 * h));
  }

  ImageSide? sideAt(
    int i, {
    ImageSide? saved,
    bool scrolling = false,
    bool spread = false,
  }) => splits(i, scrolling: scrolling, spread: spread) ? saved ?? first : null;

  /// 同图还有一半时先读它，否则由阅读器查找相邻原图。
  ImageSide? within(ImageSide? side, bool forward) =>
      side == (forward ? first : last) ? (forward ? last : first) : null;

  double fraction(ImageSide? side, double y) =>
      side == null ? y : ((side == first ? 0 : 1) + y) / 2;

  /// 分页显示已读到的页尾，滚动显示视口上沿。图号始终是原图序号。
  ({int page, ImageSide? side, double? y}) locate(
    double progress, {
    required bool scrolling,
    required bool spread,
  }) {
    final count = index.pages.length;
    final raw = progress.clamp(0.0, 1.0) * count;
    final boundary = (raw * 2).round() / 2;
    final value = (raw - boundary).abs() < 1e-9 ? boundary : raw;
    final page = (scrolling ? value.floor() : value.ceil() - 1).clamp(
      0,
      count - 1,
    );
    final part = value - page;
    final split = splits(page, scrolling: scrolling, spread: spread);
    final second = scrolling ? part >= .5 : part > .5;
    return (
      page: page,
      side: !split
          ? null
          : second
          ? last
          : first,
      y: !scrolling
          ? null
          : !split
          ? part
          : part * 2 - (second ? 1 : 0),
    );
  }

  late List<int> _other;
  int _pairRevision = -1;
  int partner(int ordinal) {
    if (_pairRevision != index._pairRevision) {
      _other = _pair();
      _pairRevision = index._pairRevision;
    }
    return _other[ordinal];
  }

  List<int> _pair() {
    final pages = index.pages;
    final result = List.generate(pages.length, (i) => i);
    var skip = options.offset;
    bool alone(int i) {
      final page = pages[i];
      return (options.singleCover && i == index.cover) ||
          page.doublePage ||
          (options.detectWide && _wide(page));
    }

    for (var i = 0; i < pages.length - 1; i++) {
      if (alone(i)) continue;
      if (skip) {
        skip = false;
        continue;
      }
      if (alone(i + 1)) continue;
      result[i] = i + 1;
      result[i + 1] = i;
      i++;
    }
    return result;
  }
}
