import 'dart:async';

import '../models/book.dart';
import '../models/book_document.dart';
import '../models/locator.dart';

enum ContentPhase { preparing, ready, failed, unavailable, invalidated }

/// 可同时携带可用值和未完成状态。例如原图失败时预览仍可用。
class ContentResult<T> {
  const ContentResult(
    this.value, {
    required this.version,
    required this.revision,
    required this.phase,
    this.covered = 0,
    this.total,
    this.error,
    this.stableCount = 0,
    this.scanProgress,
    this.canRetryScan = false,
    bool? endConfirmed,
  }) : endConfirmed = endConfirmed ?? phase == ContentPhase.ready;
  final T? value;
  final Object version;
  final int revision, covered;
  final int? total;

  /// 末章的正文还可能增长。搜索和听书只能把已封口的章节当成完整章节。
  final int stableCount;
  final ContentPhase phase;
  final Object? error;

  /// null 表示进度条可用于跳转。已有完整阅读顺序时，仍可能在核对各章长度。
  final double? scanProgress;
  final bool canRetryScan;
  final bool endConfirmed;
  ContentResult<T> withScan(double? progress, {bool retry = false}) =>
      ContentResult(
        value,
        version: version,
        revision: revision,
        phase: phase,
        covered: covered,
        total: total,
        error: error,
        stableCount: stableCount,
        endConfirmed: endConfirmed,
        scanProgress: progress,
        canRetryScan: retry,
      );
  bool get complete => phase == ContentPhase.ready;
}

/// 同一修订内目录、章表和权重一起发布。未完成时总长度为估计值。
class ContentCatalog {
  ContentCatalog(
    List<Chapter> chapters,
    List<TocNode> toc, {
    int? estimatedLength,
  }) : chapters = List.unmodifiable(chapters),
       toc = List.unmodifiable(toc),
       textLength =
           estimatedLength ??
           chapters.fold<int>(0, (sum, c) => sum + c.textLength);
  final List<Chapter> chapters;
  final List<TocNode> toc;
  final int textLength;
  Book describe(Book book) =>
      book.copyWith(chapterCount: chapters.length, textLength: textLength);
}

class ContentLease {
  ContentLease(this._release);
  Future<void> Function()? _release;
  Future<void> release() async {
    final release = _release;
    _release = null;
    await release?.call();
  }
}

/// 内容交付和文件来源相互独立。完整的导入清单可直接读取，无需订阅。
abstract interface class ContentSession {
  ContentResult<ContentCatalog> get current;
  Stream<ContentResult<ContentCatalog>> watch();
  Future<void> prepareIndex();
  Future<void> indexed();
  void presented();
  void visible(int ordinal);
  bool available(int ordinal);
  bool get hasAnchorIndex;
  int? get selected;
  int? get previous;
  Future<Locator?> resolve(Locator position);
  Future<String?> document(String path);
}

/// 来自实际排版正文的落点。fraction 使用同一批正文块的显示权重，不是文件字节比例。
typedef BodyAnchor = ({
  String chapterId,
  String blockId,
  int offset,
  double fraction,
});

/// 可按章交付精确落点的内容源。null 表示沿用原有文档解析，空表表示本章没有可用落点。
abstract interface class BodyAnchorSource {
  Future<Map<String, BodyAnchor>?> bodyAnchors(
    Chapter chapter, {
    String? fragment,
  });
}

/// 目录面板或正文仍可能持有上次分段的链接。由了解原文坐标的来源
/// 给出当前章节，再沿用普通的章内锚点读取，不在界面猜测新序号。
abstract interface class RevisedLinkSource {
  String? revisedLinkChapter(String previousId, String fragment);
}

abstract interface class ReadingOptionsReceiver {
  void configureReading({
    required bool pdfOriginal,
    required bool followBookDirection,
  });
}

extension ContentPreparation on ContentSession {
  String? revisedLinkChapter(String previousId, String fragment) {
    final source = this;
    if (source is RevisedLinkSource) {
      return (source as RevisedLinkSource).revisedLinkChapter(
        previousId,
        fragment,
      );
    }
    return null;
  }

  void configureReading({
    required bool pdfOriginal,
    required bool followBookDirection,
  }) {
    final receiver = this;
    if (receiver is ReadingOptionsReceiver) {
      (receiver as ReadingOptionsReceiver).configureReading(
        pdfOriginal: pdfOriginal,
        followBookDirection: followBookDirection,
      );
    }
  }

  Future<Map<String, BodyAnchor>?> positionsFor(
    Chapter chapter, {
    String? fragment,
  }) async {
    final source = this;
    if (source is BodyAnchorSource) {
      return (source as BodyAnchorSource).bodyAnchors(
        chapter,
        fragment: fragment,
      );
    }
    return null;
  }

  /// 等待下一次有意义的进度，不阻塞阅读。订阅时重放当前值，避免错过刚发布的更新。
  Future<void> advance(int revision, {Future<void>? cancelled}) async {
    if (current.phase == ContentPhase.preparing &&
        current.revision <= revision) {
      final updates = StreamIterator(watch());
      unawaited(prepareIndex());
      try {
        while (await (cancelled == null
            ? updates.moveNext()
            : Future.any([updates.moveNext(), cancelled.then((_) => false)]))) {
          if (updates.current.revision > revision) break;
        }
      } finally {
        await updates.cancel();
      }
    }
    if (current.error case final e?) throw e;
  }
}

abstract interface class ContentSessions {
  ContentSession? active(String id);
  Future<ContentLease?> acquire(Book book);
}
