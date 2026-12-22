import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../app/di/app_providers.dart';
import '../../view_models/reader_session_view_model.dart';
import '../../view_models/reader_view_model.dart';
import '../picture_raster.dart';
import 'page_toc_tab.dart';

class PictureTocTab extends ConsumerWidget {
  const PictureTocTab({
    super.key,
    required this.bookId,
    this.onJumped,
    required this.query,
    required this.onListChanged,
  });

  final String bookId;
  final VoidCallback? onJumped;
  final String query;
  final ValueChanged<bool> onListChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(readerSessionProvider(bookId)).value;
    if (session == null) return const SizedBox.shrink();
    final pages = session.chapters;
    final store = ref.watch(chapterContentRepositoryProvider);
    return PageTocTab(
      key: ValueKey((bookId, session.book.contentVersion)),
      bookId: bookId,
      pageCount: pages.length,
      currentPage: session.chapterIndex,
      viewButtonKey: const Key('picture-toc-view-button'),
      onJumped: onJumped,
      query: query,
      onListChanged: onListChanged,
      loadThumbnail: (index) {
        // 继续使用图片集原来的缓存规格，切换目录样式不需要重建已有缩略图。
        final page = pages[index];
        return store.pageThumbnail(bookId, page, 192, () async {
          final content = await store.chapter(bookId, page);
          final path = store.resourceAbsolutePath(
            bookId,
            session.book.contentVersion,
            content.blocks.first.resourcePath!,
          );
          return PictureRaster(path, const Size(192, 320)).thumbnail();
        });
      },
      onOpen: (index) async {
        final page = pages[index];
        final reader = ref.read(readerSessionProvider(bookId).notifier);
        if (onJumped == null) {
          ref.read(readerProvider.notifier).closePanel(collapseControls: true);
        }
        await reader.goToChapterFromToc(page.id, title: page.title);
        if (context.mounted) onJumped?.call();
      },
    );
  }
}
