import 'dart:async';

import 'package:path/path.dart' as p;

import '../../../engine/parsers/image_archive/image_archive_order.dart';
import '../online_book.dart';
import '../remote_archive.dart';
import 'opds_file.dart';
import 'opds_repository.dart';
import 'opds_source.dart';

typedef ArchiveChoice = ({OpdsEntry entry, String? image});

/// 只在读者实际等待首图时检查同一书目的原件。探测与取图分开连接，
/// 取消其中一个不会把另一个关掉。响应、选择、退出中最先发生的一项生效。
class OpdsPageOpening {
  OpdsPageOpening(this.book, {this.delay = const Duration(seconds: 5)});
  final OnlineBook book;
  final Duration delay;
  final _result = Completer<ArchiveChoice?>();
  Timer? _timer;
  OpdsFileClient? _probe;

  Future<ArchiveChoice?> start(
    String? chapterId,
    void Function(String label, void Function() choose) offer,
  ) {
    final client = book.pageStream!;
    final restored = chapterId == null
        ? -1
        : book.chapters.indexWhere((c) => c.id == chapterId);
    final index = book.selected ?? (restored < 0 ? book.chapter : restored);
    _timer = Timer(delay, () => _alternatives(client, index, offer));
    // 通过现有正文缓存交付，正式阅读时复用相同的页和临时原图。
    book
        .body(index)
        .then<void>(
          (_) => close(),
          onError: (Object error, StackTrace stack) {
            if (_result.isCompleted) return;
            _result.completeError(error, stack);
            _stopProbe();
          },
        );
    return _result.future;
  }

  void _stopProbe() {
    _timer?.cancel();
    _probe?.close();
    _probe = null;
  }

  void close() {
    if (!_result.isCompleted) _result.complete(null);
    _stopProbe();
  }

  Future<void> _alternatives(
    OpdsFileClient stream,
    int index,
    void Function(String, void Function()) offer,
  ) async {
    final current = stream.current;
    if (current == null) return;
    final info = current.bookInfo;
    final files = info.files
        .where((f) => !f.streaming && f.format.isImageArchive)
        .toList();
    for (final (number, file) in files.indexed) {
      if (_result.isCompleted) return;
      final entry = OpdsEntry(info, file);
      final probe = _probe = OpdsFileClient(
        OpdsRepository(stream.repo.client.fork()),
        OpdsSource.from(entry),
        selected: entry,
      );
      final ArchiveChoice? choice;
      try {
        choice = await _inspect(probe, current, index);
      } on Exception {
        // 服务器不支持分段、链接过期或原件无效，均不影响仍在等待的首图。
        continue;
      } finally {
        probe.close();
        if (_probe == probe) _probe = null;
      }
      if (_result.isCompleted || choice == null) continue;
      final format = file.format.code.toUpperCase();
      final suffix = files.where((f) => f.format == file.format).length > 1
          ? ' · ${file.title.isEmpty ? number + 1 : file.title}'
          : '';
      offer('改用 $format$suffix 在线阅读', () {
        if (_result.isCompleted) return;
        _result.complete(choice);
        _stopProbe();
      });
    }
  }

  Future<ArchiveChoice?> _inspect(
    OpdsFileClient client,
    OpdsEntry stream,
    int index,
  ) async {
    final checked = await client.probe();
    if (_result.isCompleted) return null;
    // 小漫画也只探测末尾目录，避免默认的 256 KiB 分块把小文件整本拉下。
    final range = RangeFile(
      client,
      checked,
      chunk: (checked.size! ~/ 4).clamp(1, 65536),
    );
    try {
      final zip = await RemoteZip.open(range, extension: checked.ext);
      if (!zip.index.isPictureCollection ||
          zip.index.images.length != book.count) {
        return null;
      }
      // PSE 只有页码，不能凭数量相同推断顺序。Divina 仅在全部文件名
      // 唯一且顺序一致时允许新建的原件定位到这张图，否则沿用原件自身进度。
      final urls = stream.file.pageUrls;
      String? image;
      if (index > 0 && urls != null && urls.length == book.count) {
        final names = orderedPictures(zip.index.images);
        final seen = <String>{};
        if (names.indexed.every((item) {
          final name = p.posix.basename(item.$2);
          return seen.add(name) &&
              urls[item.$1].pathSegments.lastOrNull == name;
        })) {
          image = names[index];
        }
      }
      return (entry: checked, image: image);
    } finally {
      await range.release();
    }
  }
}
