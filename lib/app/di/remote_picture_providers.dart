import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/diagnostics/app_errors.dart';
import '../../data/cloud/reader_contents.dart';
import '../../data/services/book_remote_pictures.dart';
import '../../domain/models/book.dart';
import 'app_providers.dart';

final remotePictureLibraryProvider = Provider<RemotePictureLibrary>((ref) {
  final library = RemotePictureLibrary(
    ref.watch(libraryRootPathProvider),
    ref.watch(cacheRootPathProvider),
    onlineCatalog: (id) {
      if (!ref.exists(chapterContentRepositoryProvider)) return null;
      final contents = ref.read(chapterContentRepositoryProvider);
      return contents is ReaderContents
          ? contents.online[id]?.epub?.pictureCatalog
          : null;
    },
  );
  ref.onDispose(library.dispose);
  return library;
});

void resumeBookPictures(ProviderContainer container) {
  final library = container.read(remotePictureLibraryProvider);
  final books = container.read(bookRepositoryProvider);
  unawaited(
    library
        .resume((id, version) async {
          final book = await books.findById(id);
          return book?.status == BookStatus.active &&
              book?.isOnline != true &&
              book?.contentVersion == version;
        })
        .catchError((Object e, StackTrace s) {
          AppErrors.report(e, s, operation: '恢复插图下载失败', notify: false);
        }),
  );
}
