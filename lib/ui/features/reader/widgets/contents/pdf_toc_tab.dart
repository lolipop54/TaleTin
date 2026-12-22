import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../view_models/pdf_book_provider.dart';
import '../../view_models/reader_session_view_model.dart';
import '../../view_models/reader_progress_return.dart';
import '../../view_models/reader_view_model.dart';
import 'page_toc_tab.dart';

class PdfTocTab extends ConsumerWidget {
  const PdfTocTab({super.key, required this.bookId});
  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(pdfBookProvider(bookId)).value;
    final session = ref.watch(readerSessionProvider(bookId)).value;
    if (book == null || session == null) return const SizedBox.shrink();
    return PageTocTab(
      key: ObjectKey(book),
      bookId: bookId,
      pageCount: book.chapters.length,
      currentPage: session.chapterIndex,
      viewButtonKey: const Key('pdf-toc-view-button'),
      loadThumbnail: (index) => book.thumbnail(index, 240),
      onOpen: (index) => _open(context, ref, index),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, int index) async {
    final book = await ref.read(pdfBookProvider(bookId).future);
    if (!context.mounted) return;
    await ref.read(readerProgressReturnProvider(bookId).notifier).jump(
      () async {
        final content = await book.content(index);
        if (!context.mounted) return;
        ref.read(readerProvider.notifier).closePanel(collapseControls: true);
        final session = ref.read(readerSessionProvider(bookId).notifier);
        await session.goToLocator(
          content.pdfPage!.anchorAt(content, bookId, content.chapterId, 0),
        );
        await session.waitForTocPosition();
      },
    );
  }
}
