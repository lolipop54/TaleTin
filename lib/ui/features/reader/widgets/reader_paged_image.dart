import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../engine/layout/chapter_layout.dart';
import '../../../../engine/layout/chapter_paginator.dart' show PageFragment;
import '../../../core/theme/reading_theme.dart';
import '../view_models/reader_session_view_model.dart';
import 'footnote_popover.dart';
import 'reader_image_gallery.dart';
import 'reader_image_viewer.dart';
import '../../../../core/io/remote_picture.dart';
import 'remote_picture_view.dart';

/// 分页和双页共用图片预览。轻点还负责脚注，长按只命中真正画出的图。
Future<bool> openPagedReaderImage(
  BuildContext context,
  WidgetRef ref, {
  required ReaderSession session,
  required ChapterLayout layout,
  required int pageIndex,
  required Offset origin,
  required Offset point,
  required String Function(String) resolveResource,
  required ReadingTheme theme,
  required bool tap,
  required bool viewImages,
  Iterable<PageFragment>? blockImages,
  double artworkShift = 0,
}) async {
  final slice = layout.page(pageIndex);
  if (slice == null) return false;
  for (final fragment in tap ? slice.fragments : slice.paintFragments) {
    final image = fragment.inlineImageAt(point);
    if (image == null) continue;
    if (!context.mounted) return true;
    if (RemotePicture.isResource(image.resourcePath)) {
      return handleRemotePicture(context, ref, session.book.id, layout.contentVersion,
          image.resourcePath, viewImages: viewImages);
    }
    if (tap &&
        await openReaderImageNote(
          context,
          ref: ref,
          bookId: session.book.id,
          chapters: session.chapters,
          link: image.noteLink,
          noteText: image.noteText,
          readingOptions: layout.options,
          imageChapter: layout.content,
          imageBlockId: fragment.block.blockId,
          sourceImage: image,
          point: origin + point,
          theme: theme,
        )) {
      return true;
    }
    if (!context.mounted) return true;
    if (!viewImages) return false;
    await showReaderFileImage(
      context,
      image.resourcePath,
      resolveResource,
      formula: image.formula != null,
    );
    return true;
  }
  for (final fragment in blockImages ?? slice.paintedImages.toList().reversed) {
    final path = fragment.block.resourcePath;
    final rect = fragment.imageRectIn(
      layout.contentSize.width,
      artworkShift: artworkShift,
    );
    if (rect == null || path == null || !rect.contains(point)) continue;
    if (!context.mounted) return true;
    if (RemotePicture.isResource(path)) {
      return handleRemotePicture(context, ref, session.book.id, layout.contentVersion,
          path, viewImages: viewImages);
    }
    if (tap &&
        await openReaderImageNote(
          context,
          ref: ref,
          bookId: session.book.id,
          chapters: session.chapters,
          link: fragment.block.noteLink,
          noteText: fragment.block.noteText,
          readingOptions: layout.options,
          imageChapter: layout.content,
          imageBlockId: fragment.block.blockId,
          point: origin + point,
          theme: theme,
        )) {
      return true;
    }
    if (!context.mounted) return true;
    if (!viewImages) return false;
    if (await tryReaderImageGallery(
      context,
      ref,
      session.book.id,
      path,
      chapterId: layout.chapterId,
      blockId: fragment.block.blockId,
    )) {
      return true;
    }
    if (context.mounted) {
      await showReaderFileImage(context, path, resolveResource);
    }
    return true;
  }
  return false;
}
