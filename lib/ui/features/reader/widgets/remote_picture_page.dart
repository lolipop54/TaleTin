import 'package:flutter/widgets.dart';

import '../../../../core/io/remote_picture.dart';
import 'book_paper.dart';
import 'page_canvas.dart';
import 'prepared_page.dart';
import 'remote_picture_view.dart';

typedef PictureSlot = ({String key, Rect rect});

Iterable<PictureSlot> pictureSlots(PageCanvas page, {double shift = 0}) sync* {
  final slice = page.layout.page(page.pageIndex);
  if (slice == null) return;
  for (final fragment in slice.paintedImages) {
    final key = fragment.block.resourcePath;
    if (key == null || !RemotePicture.isResource(key)) continue;
    final rect = fragment.imageRectIn(
      page.layout.contentSize.width,
      artworkShift: shift,
    );
    if (rect != null) yield (key: key, rect: rect);
  }
  for (final fragment in slice.paintFragments) {
    if (fragment.frameOnly || !fragment.block.hasInlineImages) continue;
    for (final image in fragment.positionedInlineImages) {
      if (RemotePicture.isResource(image.image.resourcePath)) {
        yield (key: image.image.resourcePath, rect: image.rect);
      }
    }
  }
}

Widget pageWithRemotePictures(
  Widget paper,
  List<PageCanvas> pages, {
  required List<PreparedPage> materials,
  bool spread = false,
}) {
  if (!pages.any((page) => pictureSlots(page).isNotEmpty)) return paper;
  return LayoutBuilder(
    builder: (context, constraints) {
      final size = Size(
        constraints.maxWidth / (spread ? 2 : 1),
        constraints.maxHeight,
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          paper,
          for (final (index, page) in pages.indexed)
            for (final side in [page.information?.spreadSide ?? index])
            for (final slot in pictureSlots(
              page,
              shift: spread
                  ? spreadArtworkShift(
                      size,
                      side,
                      edges: page.information?.bookEdges ?? false,
                      margins: page.layout.options.settings.pageMargins,
                    )
                  : 0,
            ))
              Positioned.fromRect(
                rect: slot.rect.shift(
                  Offset(side * size.width, 0) +
                      page.layout.options.pageOrigin(
                        size,
                        top: page.information?.top ?? 0,
                        bottom: page.information?.bottom ?? 0,
                        side: spread ? side : null,
                      ),
                ),
                child: RemotePictureView(
                  page.layout.bookId,
                  page.layout.contentVersion,
                  slot.key,
                  page.theme.secondary,
                  preparedFrame: (file) =>
                      materials[index].pictureFrame(slot.key, file),
                ),
              ),
        ],
      );
    },
  );
}
