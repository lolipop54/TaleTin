import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'book_raster_size.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/remote_picture_providers.dart';
import '../../../../core/io/remote_picture.dart';
import '../../../../data/services/book_remote_pictures.dart';
import '../../../core/widgets/book_loading.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import 'reader_image_viewer.dart';

Future<bool> handleRemotePicture(
  BuildContext context,
  WidgetRef ref,
  String id,
  int version,
  String key, {
  required bool viewImages,
}) async {
  if (!RemotePicture.isResource(key)) return false;
  final book = ref.read(remotePictureLibraryProvider).book(id, version);
  try {
    await book.open();
    if (!context.mounted) return true;
    final status = book.state(key).value;
    if (status == PictureStatus.ready) {
      if (!viewImages) return false;
      await showReaderImage(
        context,
        cachedPictureProvider(book.cachedFile(key)!, null),
      );
    } else if (book.redirectedHost(key) case final String nextHost) {
      await confirmPictureHost(context, book, key, nextHost);
    } else if (book.permitted(key)) {
      if (status == PictureStatus.failed && book.errors[key] != null) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(book.errors[key]!)));
      }
      if (status != PictureStatus.queued) book.retry(key);
    } else {
      if (book.host(key) == null) throw const FormatException();
      final displayedHosts = book.sources.toSet();
      final all = await showDialog<bool>(
        context: context,
        builder: (context) => GtDialog(
          kind: GtDialogKind.download,
          title: const Text('加载网络插图'),
          content: Text(
            '此图来自 ${book.host(key)}。加载后，来源网站可以看到你的 IP 和请求时间。'
            '${displayedHosts.length > 1 ? '\n全书图片来源：${displayedHosts.join('、')}' : ''}',
          ),
          actions: [
            GtDialogAction(
              onPressed: () => Navigator.pop(context, false),
              label: '仅加载此图',
            ),
            GtDialogAction(
              role: GtDialogActionRole.primary,
              onPressed: () => Navigator.pop(context, true),
              label: '下载本书全部插图',
            ),
          ],
        ),
      );
      if (all != null) {
        await book.allow(key, all: all, displayedHosts: displayedHosts);
      }
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('插图加载失败，请重试')));
    }
  }
  return true;
}

Future<void> confirmPictureHost(
  BuildContext context,
  BookRemotePictures book,
  String key,
  String host,
) async {
  final allow = await showDialog<bool>(
    context: context,
    builder: (context) => GtDialog(
      kind: GtDialogKind.warning,
      title: const Text('允许新的图片来源？'),
      content: Text('${book.host(key)} 将图片请求转到了 $host。允许后，该网站也能看到你的 IP 和请求时间。'),
      actions: [
        GtDialogAction(
          onPressed: () => Navigator.pop(context, false),
          label: '暂不加载',
        ),
        GtDialogAction(
          role: GtDialogActionRole.primary,
          onPressed: () => Navigator.pop(context, true),
          label: '允许此来源',
        ),
      ],
    ),
  );
  if (allow == true) await book.approveRedirect(key, host);
}

/// 静态页使用组件独立更新。翻页画布可以同步借用已经解码的帧，不启动文件读取。
final _visibleFrames = <File, Map<Object, ui.Image>>{};
ui.Image? visiblePictureFrame(File path) =>
    _visibleFrames[path]?.values.lastOrNull;

class RemotePictureView extends ConsumerStatefulWidget {
  const RemotePictureView(
    this.bookId,
    this.version,
    this.path,
    this.color, {
    this.preparedFrame,
    super.key,
  });
  final ui.Image? Function(File)? preparedFrame;
  final String bookId, path;
  final int version;
  final Color color;
  @override
  ConsumerState<RemotePictureView> createState() => _RemotePictureViewState();
}

class _RemotePictureViewState extends ConsumerState<RemotePictureView> {
  late BookRemotePictures book;
  late ValueNotifier<PictureStatus> status;
  ImageStream? _stream;
  ImageInfo? _info;
  File? _framePath;
  ImageProvider? _provider;
  late final listener = ImageStreamListener(
    _frame,
    onError: (Object _, StackTrace? s) {
      if (mounted) unawaited(book.discardUnreadable(widget.path));
    },
  );
  bool _decodeError = false;

  void _frame(ImageInfo info, bool synchronous) {
    if (!mounted) {
      info.dispose();
      return;
    }
    _info?.dispose();
    _info = info;
    _framePath = book.cachedFile(widget.path);
    if (_framePath == null) return;
    (_visibleFrames[_framePath!] ??= {})[this] = info.image;
    if (!synchronous) setState(() {});
  }

  void _release() {
    _stream?.removeListener(listener);
    _stream = null;
    _provider = null;
    final frames = _visibleFrames[_framePath];
    frames?.remove(this);
    if (frames?.isEmpty == true) _visibleFrames.remove(_framePath);
    _info?.dispose();
    _info = null;
    _decodeError = false;
  }

  void _connect() {
    book = ref
        .read(remotePictureLibraryProvider)
        .book(widget.bookId, widget.version);
    status = book.state(widget.path)..addListener(_update);
    book.visible(widget.path, true);
    unawaited(
      book.open().catchError((Object _) {
        if (mounted) setState(() => _decodeError = true);
      }),
    );
  }

  void _disconnect(String key) {
    book.visible(key, false);
    status.removeListener(_update);
    _release();
  }

  void _update() {
    if (status.value != PictureStatus.ready) _release();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void didUpdateWidget(RemotePictureView old) {
    super.didUpdateWidget(old);
    if (old.bookId != widget.bookId ||
        old.version != widget.version ||
        old.path != widget.path) {
      _disconnect(old.path);
      _connect();
    }
  }

  @override
  void dispose() {
    _disconnect(widget.path);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, box) {
        final file = book.cachedFile(widget.path);
        if (status.value == PictureStatus.ready && file != null) {
          final prepared = widget.preparedFrame?.call(file);
          if (prepared != null) {
            return RawImage(image: prepared, fit: BoxFit.contain);
          }
          final ratio = MediaQuery.devicePixelRatioOf(context);
          final provider = cachedPictureProvider(file, box.biggest * ratio);
          if (provider != _provider) {
            // 横竖屏或窗口尺寸变化时，较清晰的一帧准备好后才替换旧帧。
            _stream?.removeListener(listener);
            _provider = provider;
            _stream = provider.resolve(createLocalImageConfiguration(context))
              ..addListener(listener);
          }
        }
        if (_info != null) {
          return RawImage(image: _info!.image, fit: BoxFit.contain);
        }
        final loading =
            !_decodeError &&
            (status.value == PictureStatus.queued ||
                status.value == PictureStatus.ready);
        return Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: loading
                ? SizedBox.square(
                    dimension: 52,
                    child: BookLoading(color: widget.color),
                  )
                : Icon(
                    _decodeError || status.value == PictureStatus.failed
                        ? Icons.refresh
                        : status.value == PictureStatus.confirmHost
                        ? Icons.verified_user_outlined
                        : Icons.cloud_download_outlined,
                    color: widget.color,
                  ),
          ),
        );
      },
    ),
  );
}
