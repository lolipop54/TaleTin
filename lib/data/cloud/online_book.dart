import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../domain/services/content_session.dart';
import '../../domain/services/chapter_sections.dart';
import '../../domain/services/publication_file.dart';
import '../../domain/models/locator.dart';

import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart'
    show PdfOutlineNode, PdfrxEntryFunctions;

import '../../core/diagnostics/cloud_opening_trace.dart';
import '../../domain/models/book_document.dart';
import '../../domain/models/picture_reading.dart';
import '../../domain/use_cases/import_books.dart';
import '../../engine/parsers/epub/image_sniff.dart';
import '../../engine/normalization/text_decoding.dart';
import '../../engine/parsers/image_archive/comic_info.dart';
import '../../engine/parsers/image_archive/image_archive_order.dart';
import '../../engine/parsers/image_archive/image_archive_parser.dart';
import '../../engine/parsers/image_archive/image_archive_toc.dart';
import '../../engine/parsers/pdf/pdf_file.dart';
import '../../engine/parsers/pdf/pdf_page_pictures.dart';
import '../../engine/parsers/pdf/pdf_page_preparation.dart';
import '../../engine/parsers/pdf/pdf_import_pages.dart';
import 'cloud_read_cache.dart';
import 'cloud_store.dart';
import 'opds/opds_file.dart';
import 'remote_archive.dart';
import 'remote_epub.dart';
import 'remote_kindle.dart';
import 'online_txt_index.dart';
import 'session_text.dart';
import 'remote_file.dart';

part 'online_content.dart';
part 'online_index.dart';
part 'online_pdf_index.dart';
part 'online_preview.dart';
part 'book_session.dart';

/// 阅读页和听书服务按需持有。网络、原生 PDF 句柄和未解压条目不进全局书库。
class OnlineBook {
  OnlineBook(
    this.store,
    this.account,
    this.entry, {
    String? bookId,
    this.refresh = false,
  }) : id = bookId ?? account.key(entry.path);
  final CloudStore store;
  final CloudAccount account;
  RemoteEntry entry;
  final bool refresh;
  final String id;
  late final state = store.reading(id);
  RemoteConnection<RemoteClient>? _connection;
  // 书架重开时，实际书目随本次连接重新解析。复用这份结果，不重复查询书库。
  OpdsFileClient? get pageStream {
    final client = _connection?.client;
    return entry.directory && client is OpdsFileClient ? client : null;
  }
  List<RemoteEntry>? listedImages;
  void Function(Object)? onInvalid;
  bool _aborted = false;
  Object? _invalid;
  Object? get validationError => _invalid;
  late final _sourceKey = cloudKey(
    jsonEncode([
      if (CloudOpeningTrace.trial.isNotEmpty) CloudOpeningTrace.trial,
      account.key(entry.path),
      account.url,
      account.identity,
      if (!account.baidu) account.username,
    ]),
  );
  late final _disk = store.cacheRoot == null
      ? null
      : CloudReadCache(store.cacheRoot!, id, _sourceKey);
  late final Future<RemoteClient> _network;
  Future<RemoteClient>? _checking;
  RemoteEntry? _saved;
  // 只在缺块时等待版本。暂时不可用保留已读页，下一次缺块可重新验证。
  Future<RemoteClient> _verifiedClient() {
    final saved = _saved;
    if (_invalid != null) return Future.error(_invalid!);
    if (saved == null) return _network;
    return _checking ??= _verify(
      _network,
      saved,
    ).whenComplete(() => _checking = null);
  }

  // 打开和校验均只建一次连接。中途退出时也要归还迟到的挂载。
  Future<RemoteClient> _connect() async {
    final connection = await store.connectBook(account, entry);
    if (_aborted) {
      await connection.close();
      throw const CloudError('书籍已关闭');
    }
    _connection = connection;
    CloudOpeningTrace.mark('connected');
    return connection.client;
  }

  Future<RemoteClient> _verify(
    Future<RemoteClient> connecting,
    RemoteEntry saved,
  ) async {
    try {
      final client = await connecting;
      if (saved.directory) {
        final current = (await client.list(saved.path))
            .where((e) => !e.directory && e.image);
        if (current.length != _images.length ||
            current.any((e) => _images[e.path]?.version != e.version)) {
          throw changedFile;
        }
        CloudOpeningTrace.mark('verified-album', _images.length);
      } else {
        final current = await client.stat(saved.path, expected: saved.version);
        CloudOpeningTrace.mark('verified', current.size);
        if (current.version != saved.version) throw changedFile;
      }
      _saved = null;
      if (_sessionContent._presented) _recordIndex();
      return client;
    } catch (error) {
      if (!_aborted && !isTemporaryRemoteError(error)) {
        _invalid = error;
        _text?.stopIndex();
        await _disk?.invalidate();
        if (!_aborted) {
          if (_sessionContent._current != null) _sessionContent.changed();
          onInvalid?.call(error);
        }
      }
      rethrow;
    }
  }

  PdfFile? _pdf;
  RangeFile? _file;
  RemoteZip? _zip;
  RemoteEpub? epub;
  SessionText? _text;
  OnlineTxtIndex? get textIndex => _text?.index;
  late final _sessionContent = _BookSession(this);
  ContentSession get content => _sessionContent;
  bool _prepared = false;
  ContentSession? get openedContent => _prepared ? content : null;
  void prepared() {
    _prepared = true;
  }

  SessionText? get text => _text;
  String get sourceHash => 'cloud:${account.key(entry.path)}';
  String get publicationTitle => _comic.title.isNotEmpty
      ? _comic.title
      : p.posix.basenameWithoutExtension(entry.name).isNotEmpty
      ? ''
      : (epub?.title ?? text?.kindle?.bookTitle ?? '');
  String get publicationAuthor =>
      epub?.author ?? text?.kindle?.author ?? _comic.author;
  bool get verified => !_aborted && _invalid == null && _saved == null;
  CloudReadCache? get readCache => _disk;
  void Function()? onIndexed;
  Future<void> Function()? stopRecords;

  void _recordIndex() {
    if (!verified ||
        onIndexed == null ||
        _sessionContent._needsScan ||
        (pdf != null && !_pdfIndex.complete)) {
      return;
    }
    final notify = onIndexed;
    onIndexed = null;
    notify!();
  }

  final _ready = <int>{};
  void publishIndex() {
    if (_disposed || _aborted) return;
    if (textIndex case final next? when next.chapters.isNotEmpty) {
      CloudOpeningTrace.mark(
        next.complete ? 'txt-ready' : 'txt-part',
        next.chapters.length,
        next.source?.sourceBytes,
      );
      chapters = next.chapters;
      names = [for (final c in chapters) c.title];
    }
    _sessionContent.changed();
  }

  Object? textIndexError;
  Future<void>? _indexing;

  final _pdfIndex = _PdfIndex();
  Future<void> prepareIndex() =>
      entry.ext == '.txt' ? startTextIndex() : _prepareIndex();
  Future<void> startTextIndex() =>
      entry.ext == '.txt' ? _prepareIndex() : Future.value();

  ({String directory, String file})? _download(RangeFile file) {
    final root = store.libraryRoot;
    if (root == null || file.cacheKey == null) return null;
    final local = store.local(account.key(entry.path));
    return local != null && local.version == entry.version
        ? (directory: p.join(root, local.book), file: local.file)
        : null;
  }

  bool get hasText => epub != null || _text != null;
  // 链接和正文共享同一版本的远端资源。脚注文件未必属于可翻页的章节。
  int? linkOrdinal(String path) {
    if (epub != null) {
      final index = names.indexOf(path);
      return index < 0 ? null : index;
    }
    return _text?.kindle?.ordinal(path);
  }

  Future<String> linkTarget(String path, String fragment) async {
    final kindle = _text?.kindle;
    return kindle == null ? path : _during(() => kindle.target(path, fragment));
  }

  // 目录、锚点和脚注与正文共用原生句柄。退出时先取消网络，再等已经开始的读取归还句柄。
  Future<T> _during<T>(Future<T> Function() read) async {
    if (_aborted) throw const CloudError('书籍已关闭');
    if (_invalid case final error?) throw error;
    final done = Completer<void>();
    _inFlight.add(done.future);
    try {
      return await read();
    } finally {
      _inFlight.remove(done.future);
      done.complete();
    }
  }

  final fontIdentity = Object();

  Future<({Uint8List bytes, String digest})?> fontResource(
    String entry, {
    required void Function() onAbsent,
  }) async {
    final read = epub?.fontResource ?? _text?.kindle?.fontResource;
    if (read == null || _aborted || _invalid != null) return null;
    final font = await _during(() => read(entry, onAbsent: onAbsent));
    return _aborted || _invalid != null ? null : font;
  }

  Future<String?> linkDocument(String path) async {
    if (_aborted || _invalid != null) return null;
    if (epub case final source?) return _during(() => source.documentAt(path));
    final index = linkOrdinal(path);
    return index == null ? null : _during(() => _text!.kindle!.document(index));
  }

  /// 只读封面所需的条目。目录图片集无书内封面，不擅自把私人照片放到书架。
  Future<Uint8List?> cover() => _during(_readCover);
  Future<Uint8List?> _readCover() async {
    if (_aborted || _invalid != null || entry.directory) return null;
    if (epub != null) return epub!.cover();
    if (_text?.kindle case final kindle?) return kindle.cover();
    final zip = _zip;
    if (zip == null) return null;
    final front = _comic.cover;
    final named = names.indexWhere(namedCover);
    for (final i in {?front, if (named >= 0) named, 0}) {
      final bytes = await zip.entry(names[i]);
      if (sniffBitmapSize(bytes) != null) return bytes;
    }
    return null;
  }

  Future<ChapterContent> body(int at, {bool textOnly = false}) =>
      _body(at, textOnly: textOnly);
  final _bodies = <(int, bool), Future<ChapterContent>>{};
  final _assets = <String, String>{};
  final _smallFiles = <String, String>{};
  final _smallJobs = <int, Future<ChapterContent?>>{};
  final _nextPreviews = <int>[];
  int _previewing = 0;
  final _inFlight = <Future<void>>{};
  late List<Chapter> chapters;
  PictureIndex? pictures;
  ComicInfo _comic = ComicInfo();
  int? _frontCover;
  final scanPages = <String, int>{};
  List<TocNode>? _navigation;
  Future<List<TocNode>>? _outline;
  PdfFile? get pdf => _pdf;
  String resolve(String key) =>
      _assets[key] ??
      _smallFiles[key] ??
      epub?.resolve(key) ??
      _text?.resolveResource(key) ??
      '';
  int? selected;
  String? requestedImage;
  Directory? _session;
  List<String> names = [];
  Map<String, RemoteEntry> _images = {};
  int get count => _pdf?.document.pages.length ?? names.length;
  bool _disposed = false;
  Timer? _prefetch;
  int? _visible;
  int? _openingImage;
  Future<void> Function(OnlineBook)? onFirstPage;
  void Function()? onClosed;
  Timer? _coverTimer;

  /// 仅在实际换章时准备前进方向的一章。预读完成不会触发下一轮预读。
  /// PDF 的相邻页由 PDF 阅读器自己调度，避免在原页模式重复提取图文。
  void visible(int index) {
    if (_disposed || _aborted || _visible == index || pdf != null) {
      return;
    }
    final step = index < (_visible ?? index) ? -1 : 1;
    final opening = _visible == null;
    _visible = index;
    if (opening && onFirstPage != null) {
      // 先交付阅读页，后台封面任务不抢第一页和排版依赖。
      _coverTimer = Timer(const Duration(milliseconds: 750), () {
        if (_aborted) return;
        // 只等待 cover() 读取正文。写封面需要取得删书也持有的书籍锁，不能相互等候。
        unawaited(onFirstPage!(this));
      });
    }
    _prefetch?.cancel();
    CloudOpeningTrace.mark('visible', index);
    if (pictures != null) {
      if (_images.isNotEmpty && _disk != null) {
        final key = _imageKey(_images[names[index]]!);
        final path = _assets['res/${pictureAsset(chapters[index].id)}'];
        _disk.visibleImage = key != null && path != null
            ? (key: key, original: path)
            : null;
      }
      _preparePictures(index, step);
      return;
    }
    // 确认为逐页插图的出版物使用与图片集相同的限流队列。普通文本仍只预备相邻章。
    if (_text?.kindle?.isPicturePage(index) == true ||
        epub?.fixedLayout == true) {
      _prefetch = Timer(
        const Duration(milliseconds: 120),
        () => _preparePictures(index, step),
      );
      return;
    }
    final next = index + step;
    if (next < 0 || next >= count || _bodies.containsKey((next, false))) return;
    _prefetch = Timer(const Duration(milliseconds: 120), () {
      if (!_aborted && !_bodies.containsKey((next, false))) {
        RangeFile.adjacent(() => body(next)).ignore();
      }
    });
  }

  // 只排接下来要看的页。翻页、反向或跳转时替换未开始的任务，已经开始的
  // 下载由 body 复用。最多三个后台请求，给当前页留出一个传输位置。
  final _ahead = <int>[];
  int _warming = 0;
  void _preparePictures(int from, int step) {
    if (_aborted || _invalid != null) return;
    _ahead.clear();
    // 百度每一张都要另取链接。近八张即使已在本机，也要利用停留时间
    // 提前取下一批，避免连续翻到第九张时才开始等待网络。
    final largeAlbum = account.baidu && _images.isNotEmpty;
    if (largeAlbum) _previewAhead(from, step);
    var remaining = (largeAlbum ? 96 : 48) * 1024 * 1024;
    final pages = largeAlbum
        ? 16
        : hasText
        ? 5
        : 8;
    for (var distance = 1; distance <= pages; distance++) {
      final index = from + step * distance;
      if (index < 0 || index >= count) break;
      final name = names[index];
      remaining -=
          _images[name]?.size ??
          _zip?.index.entry(name).compressedSize ??
          8 * 1024 * 1024;
      if (remaining < 0) break;
      if (!_bodies.containsKey((index, false))) _ahead.add(index);
    }
    _fillPictures();
  }

  void _fillPictures() {
    // 预览和原图共用四条传输通道。快速翻页时留两个位置给轻量的预览。
    final limit = _visible == null
        ? 1
        : _previewing > 0
        ? 2
        : 3;
    while (!_aborted &&
        _invalid == null &&
        _warming < limit &&
        _ahead.isNotEmpty) {
      final index = _ahead.removeAt(0);
      if (_bodies.containsKey((index, false))) continue;
      _warming++;
      RangeFile.adjacent(() => body(index)).whenComplete(() {
        _warming--;
        _fillPictures();
      }).ignore(); // 失败的预读由用户实际翻到时重试。
    }
  }

  final _sinceSync = Stopwatch()..start();
  int chapter = 0, page = 0;
  String get position => '$chapter/$page';
  Map<String, String> marks = {};
  void save() {
    if (_disposed) return;
    // 读长篇时也保存驱动轮换过的授权，不必等到正常退出阅读。
    final mount = _connection?.mount;
    if (mount != null && _sinceSync.elapsed.inMinutes >= 1) {
      _sinceSync.reset();
      mount.sync().ignore();
    }
    store.saveReading(id, account.id, {
      ...state,
      'chapter': chapter,
      'page': page,
      'marks': marks,
    });
  }

  Future<void>? _opening;
  Future<void> open() => _opening ??= _prepare();

  Future<void> _prepare() async {
    store.registerReader(id, _stop);
    try {
      await _open();
      prepared();
    } catch (_) {
      await _release();
      rethrow;
    }
  }

  Future<Directory> _temporary() async {
    if (_session != null) return _session!;
    final root = await Directory(p.join(store.folder.path, 'sessions'))
        .create(recursive: true);
    return _session = await root.createTemp('read-');
  }

  Future<void> _open() async {
    CloudOpeningTrace.mark('mount');
    final connecting = _connect();
    connecting.ignore();
    // 只在阅读页能处理校验失败时先展示已读页。所有缓存缺口一律等待同版本确认。
    final canPreview = refresh && onInvalid != null && _disk != null;
    final pages = canPreview && entry.directory
        ? await _disk.album(entry.path)
        : null;
    final saved = pages != null
        ? entry
        : canPreview && !entry.directory
        ? await _disk.snapshot(entry.path)
        : null;
    if (saved != null) {
      entry = saved;
      CloudOpeningTrace.mark('snapshot', saved.size);
      _network = connecting;
      _saved = saved;
      _verifiedClient().ignore();
    } else {
      _network = connecting;
      if (refresh && !entry.directory) {
        entry = await (await connecting).stat(entry.path);
        CloudOpeningTrace.mark('stat', entry.size);
      }
    }
    if (entry.directory) {
      final files =
          pages ?? listedImages ?? await (await _network).list(entry.path);
      _images = {
        for (final item in files)
          if (!item.directory && item.image) item.path: item,
      };
      names = orderedPictures(_images.keys);
      if (pages == null) _disk?.rememberAlbum(_images.values);
      CloudOpeningTrace.mark('album', names.length);
    } else {
      final textFile = const {'.txt', '.mobi', '.azw3'}.contains(entry.ext);
      final f = _file = RangeFile(
        _network,
        entry,
        disk: _disk,
        verifiedClient: _verifiedClient,
        highLatency: account.baidu,
        chunk: _chunkSize(textFile),
        cache: store.blocks,
      );
      if (CloudReadCache.reusable(entry)) {
        f.cacheKey = cloudKey('$_sourceKey:${entry.version}:${f.chunk}');
      }
      if (f.length <= 0) throw const NoRange();
      if (f.length > ImportBooksUseCase.maxSourceBytes) {
        throw const CloudError('超过 2 GiB');
      }
      if (textFile) {
        if (account.baidu &&
            entry.ext != '.txt' &&
            f.length >= 2 * 1024 * 1024) {
          // 大部分 Kindle 书需要尾部的索引，与 PDB 头并行取同版本分块。
          final start = ((f.length - 1) ~/ f.chunk - 2) * f.chunk;
          f.read(0, 1).ignore();
          f.read(start, f.length - start).ignore();
        }
        final text = _text = SessionText(await _temporary());
        final savedChoice = TxtImportChoice.fromJson(state);
        final useSaved =
            savedChoice.charset != null ||
            savedChoice.chapterPattern != null ||
            savedChoice.forceSectionFallback;
        final choice = entry.ext != '.txt' || useSaved
            ? savedChoice
            : await savedTextChoice(_download(f), f.length) ?? savedChoice;
        await text.open(
          f,
          charset: choice.charset,
          onProgress: _sessionContent._report,
          pattern: choice.chapterPattern,
          sections: choice.forceSectionFallback,
        );
        if (text.kindle case final kindle?) {
          await kindle.restoreIndex(f, download: _download(f));
          _navigation = kindle.indexedToc;
        }
        text.kindle?.onDirectoryAdjusted = (nodes) {
          if (_aborted || text.kindle?.indexedToc != null) return;
          _navigation = nodes;
          chapters = List.of(chapters);
          _sessionContent.changed();
        };
        names = List.generate(text.count, text.name);
      } else if (entry.ext == '.pdf') {
        // PDFium 打开时会查尾部交叉引用，与文件头同时请求并共享分块。
        if (f.highLatency && f.length >= 2 * 1024 * 1024) {
          f.read(f.length - 1, 1).ignore();
          // 小 PDF 首屏可能同时引用头部、尾部和中间字体。先并行取头尾。
          // 若 PDFium 还要中间的对象，只在这一小段内并发补齐，避免多次串行往返。
        }
        await f.read(0, 1);
        try {
          _pdf = await PdfFile.openRemote(id, f.length, f.fillPdf);
        } catch (_) {
          if (f.failure != null) throw f.failure!;
          rethrow;
        }
      } else {
        final zip = _zip = await RemoteZip.open(f, extension: entry.ext);
        CloudOpeningTrace.mark('zip');
        if (entry.ext == '.epub' || zip.index.epub) {
          epub = await RemoteEpub.open(zip, await _temporary());
          await epub!.restoreIndex(f, download: _download(f));
          _navigation = epub!.fullIndex?.toc;
          names = epub!.spine;
          CloudOpeningTrace.mark('opf');
        } else {
          if (!zip.index.isPictureCollection) {
            if (CloudOpeningTrace.enabled) {
              // 只记数量，区分压缩包套压缩包、其他容器和没有图片的目录。
              final files = zip.index.sizes.keys;
              final nested = files.where(
                (name) => const {
                  '.zip',
                  '.cbz',
                  '.rar',
                  '.7z',
                  '.cbr',
                }.contains(p.posix.extension(name).toLowerCase()),
              );
              CloudOpeningTrace.mark('zip-files', files.length, nested.length);
              CloudOpeningTrace.mark('zip-images', zip.index.images.length);
            }
            throw const CloudError('没有找到可阅读的图片');
          }
          names = orderedPictures(zip.index.images);
          final meta = zip.index.metadata;
          if (meta != null &&
              zip.index.entry(meta).uncompressedSize <= 1024 * 1024) {
            try {
              _comic = ComicInfo.parse(
                decodeTextBytes(await zip.entry(meta)),
                names.length,
              );
            } on FormatException {
              // 可选元数据损坏不影响正文和按文件名查找封面。
            }
          }
          final named = names.indexWhere(namedCover);
          _frontCover = _comic.cover ?? (named < 0 ? null : named);
        }
      }
    }
    if (count == 0) throw const CloudError('没有找到可阅读的页面');
    chapter = ((state['chapter'] as int?) ?? 0).clamp(0, count - 1);
    page = (state['page'] as int?) ?? 0;
    marks = Map<String, String>.from(state['marks'] ?? {});
    if (!hasText) await _temporary();
    final selectedIndex = requestedImage == null
        ? -1
        : names.indexOf(requestedImage!);
    selected = selectedIndex < 0 ? null : selectedIndex;
    chapters =
        epub?.fullIndex?.chapters ??
        _text?.kindle?.indexedChapters ??
        textIndex?.chapters ??
        List.generate(count, _chapter);
    if (!hasText && pdf == null) {
      pictures = PictureIndex(
        [
          for (final c in chapters)
            // 未读页先按常见竖幅估算，取到页头后换成真实尺寸。
            (
              id: c.id,
              width: 3,
              height: 4,
              doublePage: _comic.spreads.contains(c.ordinal),
              damaged: false,
            ),
        ],
        rtl: _comic.rtl,
        cover: _frontCover ?? 0,
      )..pendingOriginal.addAll(Iterable.generate(chapters.length));
    }
    // 授权轮换不阻塞首屏，连接释放时仍会同步。
    if (_invalid != null) throw _invalid!;
    if (saved == null && !entry.directory) _disk?.remember(entry);
    _connection?.mount?.sync().ignore();
  }

  // PDFium 先查文件头、尾部交叉引用和同页多处对象，Kindle 的结构索引也成组出现。
  // 百度一次往返常超过一秒，按格式合并相邻请求。小文件避免过度预读。
  int _chunkSize(bool textFile) {
    if (!account.baidu) {
      return textFile || entry.ext == '.epub' ? 65536 : RangeFile.block;
    }
    final size = entry.size ?? 0;
    if (entry.ext == '.pdf' && size > 4 * 1024 * 1024) return 640 * 1024;
    if (size >= 1024 * 1024 &&
        const {'.pdf', '.mobi', '.azw3'}.contains(entry.ext)) {
      return RangeFile.block;
    }
    return 65536;
  }

  String label(int index) =>
      _text?.kindle?.indexedChapters?[index].title ??
      _text?.name(index) ??
      epub?.label(index) ??
      (_pdf != null ? '第 ${index + 1} 页' : p.posix.basename(names[index]));
  String? _imageKey(RemoteEntry item) => CloudReadCache.reusable(item)
      ? cloudKey(jsonEncode([_sourceKey, item.path, item.version]))
      : null;

  Future<Uint8List> image(int index, int width) async {
    if (_pdf != null) return _pdf!.render(index, width);
    final name = names[index];
    if (_zip != null) return _zip!.entry(name);
    final item = _images[name]!;
    final key = _imageKey(item);
    if (key != null) {
      final cached =
          store.blocks.get(key, 0) ?? await _disk?.read(key, 0, item.size);
      if (cached != null) return cached;
    }
    CloudOpeningTrace.mark('image', index, item.size);
    // 恢复定位后，真正需要的第一张可能与会话的初始章节不同。
    _openingImage ??= index;
    final opening = _visible == null && _openingImage == index;
    // 百度首图只占一条通道，另外三条可以同时取本页和后两页的预览。
    if (opening && account.baidu) {
      _previewFor(index).ignore();
      _previewAhead(index, 1);
    }
    final bytes = await (await _verifiedClient()).image(
      item,
      // 只有一张时无邻图可预读，保留三段并行以便尽快看清原图。
      first: opening && count == 1,
      onHeaders: () {
        if (opening && _visible == null) _preparePictures(index, 1);
      },
    );
    CloudOpeningTrace.mark('image-ready', index, bytes.length);
    // 较远的图片只写本次阅读的临时原图，不挤掉重开时最需要的邻页。
    final nearby = (index - (_visible ?? _openingImage!)).abs() <= 8;
    if (!_aborted && key != null && (!account.baidu || nearby)) {
      store.blocks.put(key, 0, bytes, book: id);
      _disk?.put(key, 0, bytes);
    }
    return bytes;
  }

  void abort() {
    _aborted = true;
    _sessionContent._retry?.cancel();
    _text?.stopIndex();
    _coverTimer?.cancel();
    _prefetch?.cancel();
    _connection?.client.close();
  }

  Future<void> _stop() => close(background: true);
  Future<void>? _closing;
  Future<void> close({bool background = false}) =>
      _closing ??= _close(background);
  Future<void> _close(bool background) async {
    if (!background) CloudOpeningTrace.end();
    _disposed = true;
    abort();
    try {
      // 取消可能与挂载或远端目录返回同时发生，等准备流程归还它申请的资源。
      try {
        await _opening;
      } catch (_) {
        return; // _prepare 已清理失败的句柄。
      }
      await _release();
    } finally {
      onClosed?.call();
    }
  }

  Future<void> _release() async {
    abort();
    try {
      await stopRecords?.call();
      await Future.wait(_inFlight.toList());
      pictures?.close();
      await _pdf?.close();
      await _text?.close();
      await _sessionContent._changes.close();
      await _file?.release();
      await _disk?.finish();
    } finally {
      _pdf = null;
      _zip = null;
      _text = null;
      epub = null;
      try {
        await _connection?.close();
      } finally {
        store.unregisterReader(id, _stop);
        _connection = null;
        if (_session != null && await _session!.exists()) {
          await _session!.delete(recursive: true);
        }
        _session = null;
      }
    }
  }
}
