part of 'reader_image_gallery.dart';

/// 双页和条漫共用。正在准备首图时快速重复点击不会打开多层相册。
class PictureGalleryOpener {
  bool _opening = false;

  // 满屏都是图片时仍要能调出控制栏。翻页只保留两端窄边，长按没有这些限制。
  static bool reserveTap(Offset point, Size size, {required bool paged}) {
    final x = point.dx / size.width;
    final y = point.dy / size.height;
    return (paged && (x < .1 || x > .9)) ||
        ((x - .5).abs() <= .1 && (y - .5).abs() <= .1);
  }

  void open(
    BuildContext context,
    WidgetRef ref,
    PictureReading reading,
    String bookId,
    String chapterId,
    bool Function(Locator) visible,
  ) {
    if (_opening || ReaderDisplayTransition.isCovering(context)) return;
    _opening = true;
    unawaited(
      tryReaderImageGallery(
        context,
        ref,
        bookId,
        chapterId,
        chapterId: chapterId,
        pictures: reading,
        isImageVisible: visible,
      ).whenComplete(() => _opening = false),
    );
  }
}

/// 图片集已有完整索引。相册用章节 ID 做取图键，翻到哪一页才生成该页的位置，
/// 无需逐章查询正文，也无需预先构造几万个位置和磁盘路径。
class _PictureGalleryPages extends ListBase<ReaderImageEntry> {
  _PictureGalleryPages(this.session, this.reading, this.contents);
  final ReaderSession session;
  final PictureReading reading;
  final ChapterContentRepository contents;

  @override
  int get length => session.chapters.length;

  @override
  ReaderImageEntry operator [](int index) {
    final chapter = session.chapters[index];
    return ReaderImageEntry(
      Locator(
        bookId: session.book.id,
        contentVersion: session.book.contentVersion,
        chapterId: chapter.id,
        blockId: 'b0',
        utf16Offset: 0,
        resourceHref: chapter.href,
        affinity: LocatorAffinity.before,
      ),
      chapter.id,
    );
  }

  @override
  set length(int value) => throw UnsupportedError('图片目录只读');

  @override
  void operator []=(int index, ReaderImageEntry value) =>
      throw UnsupportedError('图片目录只读');

  Future<ReaderGalleryFrame> load(String id, BuildContext context) async {
    final index = reading.index.byId[id]!;
    final page = reading.index.pages[index];
    final book = session.book;
    final pixels =
        MediaQuery.sizeOf(context) *
        (2 * MediaQuery.devicePixelRatioOf(context));
    if (!page.damaged) {
      final content = await contents.chapter(book.id, session.chapters[index]);
      if (!context.mounted) throw StateError('图片窗口已关闭');
      final path = contents.resourceAbsolutePath(
        book.id,
        book.contentVersion,
        content.blocks.single.resourcePath!,
      );
      try {
        final frame = await PictureRaster(
          path,
          pixels,
          cover: true,
        ).galleryFrame();
        return ReaderGalleryFrame(
          RawImage(image: frame.image, fit: BoxFit.contain),
          frame.dispose,
          imageSize: Size(
            frame.image.width.toDouble(),
            frame.image.height.toDouble(),
          ),
        );
      } on Exception {
        // 单张坏图占住原来的页号，用户仍能继续滑到后面的图片。
      }
    }
    return ReaderGalleryFrame(
      Center(
        child: Icon(Icons.broken_image_outlined, color: GtColors.dark.textMuted, size: 36),
      ),
      () {},
      imageSize: Size(page.width.toDouble(), page.height.toDouble()),
    );
  }
}
