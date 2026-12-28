import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/book.dart';
import '../../domain/services/content_session.dart';
import '../../data/cloud/downloads.dart';
import '../../data/cloud/reader_contents.dart';
import '../../data/cloud/online_marks.dart';
import '../../data/cloud/opds/opds_opening.dart';
import '../../data/cloud/webdav.dart';
import '../../ui/features/cloud/cloud_model.dart';
import 'app_providers.dart';

typedef _Target = ({DavEntry? entry, String? image});
typedef OpeningAction = ({String label, void Function() select});

class OpeningFailure implements Exception {
  const OpeningFailure(this.message, {this.download});
  final String message;
  final Object? download;
}

/// 只有应用组装处解释路由附带的来源参数。阅读页只持有一次可释放的使用权。
Future<ContentLease?> attachBookInput(
  WidgetRef ref,
  Book book, {
  required Object? Function() extra,
  required void Function() waiting,
  required void Function(ContentLease) retained,
  required void Function(OpeningFailure) invalidated,
  required void Function(OpeningAction? action) alternatives,
  required bool Function(String id, Object target) redirect,
}) async {
  if (!book.isOnline) return null;
  waiting();
  final target = extra();
  final choice = target is _Target ? target : null;
  final repo = ref.read(chapterContentRepositoryProvider) as ReaderContents;
  final db = ref.read(appDatabaseProvider);
  final model = await ref.read(cloudProvider.future);
  if (!ref.context.mounted) return null;
  final source = repo.retain(
    book.id,
    () => model.reader(book.id, choice?.entry, choice?.image),
  );
  var attached = false, released = false;
  OpdsPageOpening? pages;
  final lease = ContentLease(() async {
    released = true;
    pages?.close();
    attached = false;
    source.onInvalid = null;
    await repo.release(source);
  });
  // 路由可以在首个请求返回前关闭，立刻交出取消权。
  retained(lease);
  try {
    source.onInvalid = (error) {
      if (attached) invalidated(OpeningFailure(cloudMessage(error)));
    };
    await source.open();
    if (!ref.context.mounted) return null;
    source.prepared();
    if (source.marks.isNotEmpty) await importOnlineMarks(source, db);
    if (source.validationError case final error?) throw error;
    if (source.pageStream != null) {
      if (released || !ref.context.mounted) return null;
      // 保留开书页的取消入口，等实际恢复页准备好才交给阅读器。
      alternatives(null);
      final positions = ref.read(readingPositionRepositoryProvider);
      final saved = await positions.load(book.id);
      if (released || !ref.context.mounted) return null;
      pages = OpdsPageOpening(source);
      final archive = await pages.start(saved?.locator.chapterId, (
        label,
        select,
      ) {
        if (!released && ref.context.mounted) {
          alternatives((label: label, select: select));
        }
      });
      if (released || !ref.context.mounted) return null;
      if (archive != null) {
        // 仅在用户主动选择后才建原件链接。原件已有进度时绝不套用逐页版页码。
        alternatives(null);
        final next = await model.link(source.account, archive.entry);
        if (released || !ref.context.mounted) return null;
        if (next.status == BookStatus.removed) {
          throw const CloudError('书籍已移除');
        }
        final restore = await positions.load(next.id);
        if (released || !ref.context.mounted) return null;
        final _Target target = (
          entry: archive.entry,
          image: restore == null ? archive.image : null,
        );
        if (!redirect(next.id, target)) throw const CloudError('书籍准备失败');
        await lease.release();
        return null;
      }
    }
    attached = true;
    return lease;
  } catch (error) {
    final failure = OpeningFailure(
      cloudMessage(error),
      download: error is NoRange ? source.entry : null,
    );
    await lease.release();
    throw failure;
  }
}
