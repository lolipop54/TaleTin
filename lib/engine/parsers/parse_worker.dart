/// 解析工作的可取消 worker isolate（设计文档 6.1）。
///
/// 解压与正文转换在独立的 worker 里执行，取消时等待它退出。
/// worker 只写调用方给出的暂存目录，终止不会留下可见的半本书。
/// worker 内不能使用平台通道，因此 TXT 的转码在进入 worker 之前完成。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:direct_read_rust/direct_read_rust.dart';

import '../../core/diagnostics/import_timing.dart';
import '../../core/concurrency/background_compute.dart';
import '../../core/errors/import_error.dart';
import '../../core/io/source_digest.dart';
import '../../domain/models/book.dart';
import '../../domain/models/book_document.dart';
import '../../domain/models/import_job.dart';
import '../../domain/services/book_parser.dart';
import 'epub/epub_parser.dart';
import 'mobi/mobi_parser.dart';
import 'txt/txt_parser.dart';
import 'pdf/pdf_parser.dart';
import 'image_archive/image_archive_parser.dart';
import '../normalization/source_position_cache.dart';
import '../../domain/models/source_position_preparation.dart';

/// 在 worker isolate 里执行一次解析。
class ParseWorker {
  const ParseWorker();

  Future<BookDocument> run({
    required ParseRequest request,
    required ParseProgress onProgress,
    required CancelToken cancel,
    ParseCover? onCover,
  }) async {
    if (request.format == BookFormat.pdf) {
      // PDFium不是线程安全库。PDF的原生任务统一交给主isolate持有的引擎工作队列，
      // 避免导入worker结束后原生字体回调仍指向已销毁的isolate。
      final before = File(request.sourcePath).statSync();
      final document = await const PdfParser().parse(
        request,
        onCover: onCover,
        onProgress: (value) {
          if (cancel.isCancelled()) {
            throw const ImportFailure(ImportErrorCode.cancelled);
          }
          onProgress(value);
        },
      );
      if (cancel.isCancelled()) {
        throw const ImportFailure(ImportErrorCode.cancelled);
      }
      final after = File(request.sourcePath).statSync();
      if (before.size != after.size || before.modified != after.modified) {
        throw const ImportFailure(ImportErrorCode.unknown, '导入期间原文件发生变化，请重试');
      }
      await backgroundCompute(_writeManifestSnapshot, (request, document));
      return document;
    }
    final receivePort = ReceivePort();
    final isolate = await _spawn(request, receivePort.sendPort);
    final completer = Completer<BookDocument>();
    var settled = false;
    var cancelling = false;
    Future<void>? digestTask;

    SendPort? cancelPort;
    Timer? stopTimeout;
    void requestStop() {
      if (settled || cancelling || !cancel.isCancelled()) return;
      cancelling = true;
      if (request.format != BookFormat.epub && !request.format.isMobi) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      // Windows 上直接杀掉解析任务会跳过归档的 close，导致原文件无法移动。
      // 先在批次边界停下，只有解析迟迟不退出时才走原先的强制停止。
      cancelPort?.send(true);
      stopTimeout = Timer(const Duration(seconds: 2), () {
        isolate.kill(priority: Isolate.immediate);
      });
    }

    final cancelWatch = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => requestStop(),
    );

    receivePort.listen((message) {
      if (settled) return;
      if (message is SendPort) {
        if (cancelling) {
          message.send(const ImportFailure(ImportErrorCode.cancelled));
          return;
        }
        // 校验任务由导入入口持有。解析任务即使被取消，清理也会等文件关闭。
        digestTask = _sendDigest(request.sourcePath, message);
        return;
      }
      if (message is Map) {
        if (message['cancelPort'] case final SendPort port) {
          cancelPort = port;
          // 刚启动时就取消，也要先等工作线程送来控制端口。
          if (cancelling) {
            port.send(true);
          } else {
            requestStop();
          }
          return;
        }
        if (cancelling) return;
        if (message['cover'] case final Uint8List bytes) {
          onCover?.call(bytes);
          if (cancelPort != null) requestStop();
          return;
        }
        if (message.containsKey('progress')) {
          onProgress((message['progress'] as num?)?.toDouble());
          if (cancelPort != null) requestStop();
          return;
        }
        final document = message['document'];
        if (document is BookDocument) {
          settled = true;
          completer.complete(document);
          return;
        }
        final failure = message['failure'];
        if (failure is String) {
          settled = true;
          completer.completeError(
            ImportFailure(
              ImportErrorCode.fromCode(failure),
              message['detail'] as String?,
            ),
          );
        }
        return;
      }
      // onExit：worker 提前结束且没有回传结果
      settled = true;
      completer.completeError(
        cancel.isCancelled()
            ? const ImportFailure(ImportErrorCode.cancelled)
            : const ImportFailure(ImportErrorCode.unknown, '解析进程提前结束'),
      );
    });

    try {
      return await completer.future;
    } finally {
      cancelWatch.cancel();
      stopTimeout?.cancel();
      receivePort.close();
      // 正常结束或异常都终止 worker，释放解析期间占用的内存
      isolate.kill(priority: Isolate.immediate);
      await digestTask;
    }
  }

  static Future<void> _sendDigest(String path, SendPort target) async {
    try {
      target.send(await parallelImportDigest(path));
    } catch (error) {
      target.send(ImportFailure(ImportErrorCode.unknown, '$error'));
    }
  }

  static Future<Isolate> _spawn(ParseRequest request, SendPort sendPort) async {
    final errors = ReceivePort();
    try {
      return await Isolate.spawn(
        _workerMain,
        _WorkerRequest(
          request: request,
          sendPort: sendPort,
          features: ProcessingFeatures.mask,
        ),
        onError: errors.sendPort,
        onExit: sendPort,
        errorsAreFatal: true,
        debugName: 'gt-parse-${request.format.code}',
      );
    } on IsolateSpawnException catch (error) {
      throw ImportFailure(ImportErrorCode.unknown, '解析任务启动失败：$error');
    } finally {
      errors.close();
    }
  }
}

/// 传给 worker 的参数。
class _WorkerRequest {
  const _WorkerRequest({
    required this.request,
    required this.sendPort,
    required this.features,
  });

  final ParseRequest request;
  final SendPort sendPort;
  final int features;
}

Future<String> _requestDigest(SendPort parent) async {
  final reply = ReceivePort();
  try {
    parent.send(reply.sendPort);
    final value = await reply.first;
    if (value is ImportFailure) throw value;
    return value as String;
  } finally {
    reply.close();
  }
}

/// worker 入口：解析 + 写清单，结果与进度经 [SendPort] 回传。
Future<void> _workerMain(_WorkerRequest message) async {
  ProcessingFeatures.configureExperiment(message.features);
  final sendPort = message.sendPort;
  final request = message.request;
  final publication =
      request.format == BookFormat.epub || request.format.isMobi;
  var cancelled = false;
  final commands = publication ? ReceivePort() : null;
  if (commands != null) {
    commands.listen((_) => cancelled = true);
    sendPort.send({'cancelPort': commands.sendPort});
  }
  final timing = traceImportPerf && request.format == BookFormat.epub
      ? ImportTiming('epub_worker')
      : null;
  try {
    final BookDocument document;
    final sourceBefore = request.indexedContent
        ? File(request.sourcePath).statSync()
        : null;
    // 记录原件状态之后再发起校验，完成后仍要核对原件是否变化。
    Future<String>? pendingDigest;
    if (publication &&
        sourceBefore != null &&
        sourceBefore.size >= 8 * 1024 * 1024 &&
        ProcessingFeatures.nativeHash) {
      pendingDigest = _requestDigest(sendPort);
      // 解析失败时可能提前退出。校验失败仍在生成索引时通过 await 抛出。
      pendingDigest.ignore();
    }
    if (request.format == BookFormat.txt) {
      document = await const TxtParser().parse(
        request,
        onProgress: (fraction) => sendPort.send({'progress': fraction}),
        isCancelled: _neverCancelled,
      );
    } else if (request.format == BookFormat.pdf) {
      document = await const PdfParser().parse(
        request,
        onCover: (bytes) => sendPort.send({'cover': bytes}),
        onProgress: (fraction) => sendPort.send({'progress': fraction}),
      );
    } else if (request.format.isImageArchive) {
      document = await const ImageArchiveParser().parse(
        request,
        onCover: (bytes) => sendPort.send({'cover': bytes}),
        onProgress: (fraction) => sendPort.send({'progress': fraction}),
      );
    } else if (request.format.isMobi) {
      document = await const MobiParser().parse(
        request,
        pendingDigest: pendingDigest,
        onCover: (bytes) => sendPort.send({'cover': bytes}),
        onProgress: (fraction) => sendPort.send({'progress': fraction}),
        isCancelled: () => cancelled,
      );
    } else {
      document = await const EpubParser().parse(
        request,
        pendingDigest: pendingDigest,
        onCover: (bytes) => sendPort.send({'cover': bytes}),
        onProgress: (fraction) => sendPort.send({'progress': fraction}),
        isCancelled: () => cancelled,
      );
    }
    if (cancelled) throw const ImportFailure(ImportErrorCode.cancelled);
    timing?.mark('parser');
    if (sourceBefore != null) {
      final after = File(request.sourcePath).statSync();
      if (sourceBefore.size != after.size ||
          sourceBefore.modified != after.modified) {
        throw const ImportFailure(
          ImportErrorCode.decodeFailed,
          '导入期间原文件发生变化，请重试',
        );
      }
    }
    _writeManifest(request, document);
    timing?.mark('manifest_encode_write');
    timing?.report();
    sendPort.send({'document': document});
  } on ImportFailure catch (failure) {
    sendPort.send({'failure': failure.code.code, 'detail': failure.detail});
  } catch (error) {
    sendPort.send({
      'failure': ImportErrorCode.unknown.code,
      'detail': '$error',
    });
  } finally {
    commands?.close();
  }
}

/// 写 `content/<版本>/manifest.json`：封面、嵌套目录、章节清单与提示。
void _writeManifest(ParseRequest request, BookDocument document) {
  final file = File(p.join(request.workDir, 'manifest.json'));
  file.parent.createSync(recursive: true);
  final manifest = document.toManifestJson();
  if (request.format == BookFormat.txt) {
    manifest['txtHeadingRevision'] = txtHeadingRulesRevision;
  }
  manifest['positionRules'] = sourcePositionRules(
    request.format.code,
    hasRemotePictures: document.sourceIndex?.remotePictures?.isNotEmpty == true,
    charset: request.txt?.charset,
    chapterPattern: request.txt?.chapterPattern,
    forceSections: request.txt?.forceSectionFallback ?? false,
    usesIndentedTxtHeadings: document.usesIndentedTxtHeadings,
    usesCombinedTxtHeadings: document.usesCombinedTxtHeadings,
  );
  file.writeAsStringSync(jsonEncode(manifest), flush: false);
  SourcePositionCache.write(request.workDir, document.locationMatches);
}

/// TXT 的扫描任务沿用直接终止的取消方式。
bool _neverCancelled() => false;

void _writeManifestSnapshot((ParseRequest, BookDocument) input) =>
    _writeManifest(input.$1, input.$2);
