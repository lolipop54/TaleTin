import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui show Image;

import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../domain/models/locator.dart';
import '../../../../domain/models/picture_reading.dart';
import '../../../../domain/repositories/chapter_content_repository.dart';
import '../../../../domain/services/reader_image_sequence.dart';
import '../../../../engine/layout/chapter_layout.dart' show LayoutCancelled;
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../view_models/reader_session_view_model.dart';
import '../../../../app/di/source_book_providers.dart';
import '../view_models/reader_source_change.dart';
import '../../../../domain/models/book_document.dart';
import 'reader_gallery_frame.dart';
import 'reader_gallery_pager.dart';
import 'reader_image_viewer.dart';
import 'picture_raster.dart';
import 'reader_display_transition.dart';

part 'picture_gallery.dart';

/// 单页、双页和滚动共用本地插图预览。需要回到另一张图的位置时，
/// 由相册关闭流程完成阅读位置的交接。
Future<void> showReaderBookImage(
  BuildContext context,
  WidgetRef ref,
  String path, {
  required String bookId,
  required String chapterId,
  required String blockId,
  required String Function(String) resolveResource,
  bool Function(Locator)? isImageVisible,
}) async {
  final opened = await tryReaderImageGallery(
    context,
    ref,
    bookId,
    path,
    chapterId: chapterId,
    blockId: blockId,
    isImageVisible: isImageVisible,
  );
  if (!opened && context.mounted) {
    await showReaderFileImage(context, path, resolveResource);
  }
}

/// 先显示点击的图片，再后台查找连续图片；关闭前回到最后看的图片。
Future<bool> tryReaderImageGallery(
  BuildContext context,
  WidgetRef ref,
  String bookId,
  String resourcePath, {
  String? chapterId,
  String? blockId,
  PictureReading? pictures,
  ShownPhoto? shown,
  bool Function(Locator)? isImageVisible,
  Future<ReaderGalleryFrame> Function(String, BuildContext) loadFrame =
      ReaderGalleryFrame.load,
}) async {
  final session = ref.read(readerSessionProvider(bookId)).requireValue;
  final contents = ref.read(chapterContentRepositoryProvider);
  final notifier = ref.read(readerSessionProvider(bookId).notifier);
  final archive = pictures == null
      ? null
      : _PictureGalleryPages(session, pictures, contents);
  final imageChapters = <String, Chapter>{};
  final chapterById = {for (final c in session.chapters) c.id: c};
  ReaderImageSequence remember(ReaderImageSequence value) {
    for (final image in value.images) {
      imageChapters[image.path] = chapterById[image.locator.chapterId]!;
    }
    final extend = value.extend;
    return extend == null
        ? value
        : ReaderImageSequence(
            value.images,
            value.initialIndex,
            extend: (i) async => remember(await extend(i)),
          );
  }

  Future<ReaderImageSequence?> sequence({
    bool currentOnly = false,
    bool Function()? isActive,
  }) async {
    final result = await readerImageSequence(
      contents: contents,
      book: session.book,
      chapters: session.chapters,
      chapterId: chapterId ?? session.chapter.id,
      resourcePath: resourcePath,
      blockId: blockId,
      currentOnly: currentOnly,
      available: contents.session(bookId)?.available,
      isActive: isActive,
    );
    return result == null ? null : remember(result);
  }

  Future<ReaderGalleryFrame> preparedFrame(
    String path,
    BuildContext context,
  ) async {
    if (archive != null) return archive.load(path, context);
    // 查序不提取整本图片。展示目标前读它所在的一章，再解码完整资源。
    if (imageChapters[path] case final chapter?) {
      await contents.chapter(bookId, chapter);
    }
    if (!context.mounted) throw StateError('图片窗口已关闭');
    return loadFrame(path, context);
  }

  final initial = archive == null
      ? await sequence(currentOnly: true)
      : ReaderImageSequence(archive, archive.reading.index.byId[chapterId]!);
  if (initial == null) return false;
  if (!context.mounted) return true;
  ReaderGalleryFrame first;
  try {
    // 图片已解码时立即复用像素，原图就绪后在弹窗内补清晰度。
    first = archive != null && shown != null
        ? archive.frame(
            initial.initialIndex,
            ImageInfo(image: shown.image.clone()),
            upgrade: shown.resource,
          )
        : await preparedFrame(
            initial.images[initial.initialIndex].path,
            context,
          );
  } catch (appError, appStack) {
    AppErrors.report(appError, appStack, operation: '打开图片失败', notify: false);
    if (context.mounted) {
      AppErrors.report(appError, appStack, operation: '打开图片失败');
    }
    return true;
  }
  if (!context.mounted) {
    first.dispose();
    return true;
  }
  final route = DialogRoute<void>(
    context: context,
    useSafeArea: false,
    barrierDismissible: false,
    barrierColor: Colors.black,
    builder: (_) => ReaderImageGallery(
      sequence: initial,
      // 漫画的翻页方向按书设置，文字书继续跟随当前排版。
      reverseReading: pictures?.rtl ?? session.layout?.rightToLeft ?? false,
      first: first,
      pending: archive?.reading.index.pendingOriginal.contains,
      loadSequence: archive == null
          ? (isActive) => sequence(isActive: isActive)
          : null,
      loadFrame: preparedFrame,
      onClose: (locator) async {
        var step = 'checkSource';
        ReaderSession? current;
        SpreadPageRef? spreadLeft;
        try {
          if (ref.read(readerSourceChangeProvider(bookId))) return;
          current = ref.read(readerSessionProvider(bookId)).value;
          if (current == null) return;
          if (!identical(current.book, session.book)) {
            step = 'resolveSourcePosition';
            final found = await ref
                .read(sourcePositionResolverProvider)
                .resolve(
                  locator.copyWith(needsRelocation: true),
                  current.chapters,
                );
            if (found == null) return;
            locator = found;
          } else if (isImageVisible?.call(locator) == true) {
            // 正文仍能看到最后查看的图片，保留页首文字和图内的滚动距离。
            return;
          }
          await notifier.goToImage(
            locator,
            onStep: (name, [left]) {
              step = name;
              if (left != null) spreadLeft = left;
            },
          );
        } catch (error, stack) {
          if (context.mounted &&
              (isSourceChange(error) ||
                  ref.read(readerSourceChangeProvider(bookId)))) {
            ref.read(readerSourceChangeProvider(bookId).notifier).markChanged();
            return;
          }
          // 其他入口会忽略正常取消。这里已经要向用户提示失败，需留下取消原因。
          final from = current ?? session;
          final options = from.layout?.options;
          final left = spreadLeft;
          AppErrors.report(
            error,
            stack,
            operation: '返回图片位置失败',
            notify: !isExpectedAppCancellation(error),
            recordCancellation: true,
            details: {
              'step': step,
              'format': from.book.format.name,
              'original': from.isOriginal,
              'scrolling': from.scrolling,
              'landscape': options?.settings.landscape,
              'spread': options?.settings.spreadEnabled,
              'chapter': from.chapterIndex,
              'page': from.pageIndex,
              'targetChapter': from.chapters.indexWhere(
                (chapter) => chapter.id == locator.chapterId,
              ),
              if (left != null) ...{
                'targetLeftChapter': from.chapters.indexWhere(
                  (chapter) => chapter.id == left.layout.chapterId,
                ),
                'targetLeftPage': left.pageIndex,
              },
              if (error is LayoutCancelled) 'cancelReason': error.reason.name,
            },
          );
          rethrow;
        }
      },
    ),
  );
  await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  return true;
}

/// 原书图片URL的前两段为书籍ID和正文版本，其余是归档内资源路径。
String galleryResourcePath(String url) =>
    'res/${Uri.parse(url).pathSegments.skip(2).join('/')}';

class ReaderImageGallery extends StatefulWidget {
  const ReaderImageGallery({
    super.key,
    required this.sequence,
    this.reverseReading = false,
    required this.first,
    required this.onClose,
    this.loadSequence,
    this.pending,
    this.loadFrame = ReaderGalleryFrame.load,
  });
  final bool reverseReading;
  final ReaderImageSequence sequence;
  final bool Function(int)? pending;
  final ReaderGalleryFrame first;
  final Future<void> Function(Locator locator) onClose;
  final Future<ReaderImageSequence?> Function(bool Function() isActive)?
  loadSequence;
  final Future<ReaderGalleryFrame> Function(String, BuildContext) loadFrame;
  @override
  State<ReaderImageGallery> createState() => _ReaderImageGalleryState();
}

class _ReaderImageGalleryState extends State<ReaderImageGallery> {
  late ReaderImageSequence _sequence = widget.sequence;
  late int _index = widget.sequence.initialIndex;
  late bool _discovering = widget.loadSequence != null;
  bool _closing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // 当前图先画出来，整段图片数量和邻图准备都不参与窗口首次打开的等待。
    WidgetsBinding.instance.addPostFrameCallback((_) => _discover());
  }

  Future<void> _discover() async {
    final load = widget.loadSequence;
    if (load == null || !mounted) return;
    try {
      final complete = await load(() => mounted && !_closing);
      if (!mounted) return;
      if (complete == null) throw StateError('图片顺序无法读取');
      setState(() {
        _sequence = complete;
        _index = complete.initialIndex;
        _discovering = false;
      });
    } catch (appError, appStack) {
      AppErrors.report(appError, appStack, operation: '读取其他图片失败');
      if (mounted) {
        setState(() {
          _discovering = false;
          _error = '其他图片读取失败，请重新打开重试';
        });
      }
    }
  }

  bool _expanding = false;
  Future<void> _more() async {
    if (_expanding || _closing || _sequence.extend == null) return;
    _expanding = true;
    final at = _index;
    final origin = _sequence.initialIndex;
    try {
      final snapshot = await _sequence.extend!(at);
      if (!mounted || _closing) return;
      setState(() {
        _index += snapshot.initialIndex - _sequence.initialIndex;
        _sequence = snapshot;
      });
      if (_index - snapshot.initialIndex != at - origin) {
        scheduleMicrotask(_more);
      }
    } catch (e, s) {
      if (mounted && !_closing) {
        AppErrors.report(e, s, operation: '读取相邻图片失败', notify: false);
      }
    } finally {
      _expanding = false;
    }
  }

  Future<void> _close() async {
    // 关闭只按已显示的图定位，不能让邻图下载或横滑收尾锁住返回键。
    if (_closing) return;
    setState(() => _closing = true);
    try {
      await widget.onClose(_sequence.images[_index].locator);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '正文定位失败，请重试关闭图片';
          _closing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _close();
    },
    child: AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _close,
          child: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                AbsorbPointer(
                  absorbing: _closing,
                  child: ReaderGalleryPager(
                    pending: widget.pending,
                    reverseReading: widget.reverseReading,
                    first: widget.first,
                    initialIndex: _sequence.initialIndex,
                    count: _sequence.images.length,
                    load: (index, context) =>
                        widget.loadFrame(_sequence.images[index].path, context),
                    closing: _closing,
                    onChanged: (index) {
                      setState(() {
                        _index = index;
                        _error = null;
                      });
                      unawaited(_more());
                    },
                    onError: () => setState(() => _error = '图片无法打开，请重试'),
                    onBlankTap: _close,
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: GtButton.icon(
                    tooltip: '关闭图片',
                    onPressed: _close,
                    style: IconButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.black54,
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.close),
                  ),
                ),
                if (_discovering ||
                    (_sequence.extend == null && _sequence.images.length > 1))
                  Positioned(
                    bottom: 16,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Text(
                        _discovering
                            ? '正在准备其他图片…'
                            : '${_index + 1} / ${_sequence.images.length}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                if (_error != null)
                  Positioned(
                    bottom: 44,
                    left: 16,
                    right: 16,
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
