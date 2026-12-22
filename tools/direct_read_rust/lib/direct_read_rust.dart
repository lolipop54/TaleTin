// Copyright (c) 2026 GT Reader contributors. GPL-3.0-only, see LICENSE.
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';
import 'native_buffer.dart';
import 'src/third_party/scan.g.dart';
import 'text_decoder.dart';
import 'processing_features.dart';
import 'byte_processing.dart';
export 'text_decoder.dart';
export 'processing_features.dart';
export 'byte_processing.dart';

class NativeTxtLine {
  const NativeTxtLine(this.start, this.end, this.text, this.normalized);
  final int start, end;
  final String text, normalized;
}

/// One stream owns one native handle; callers close it on completion and cancellation.
class NativeTxtStream implements Finalizable {
  NativeTxtStream({
    String charset = 'UTF-8',
    int offset = 0,
    bool boundariesOnly = false,
    bool hashSource = false,
  }) : _handle = gt_txt_open(
         boundariesOnly ? 3 : nativeEncoding(charset),
         offset,
       ) {
    if (hashSource) gt_txt_hash_enable(_handle);
    _finalizer.attach(this, _handle, detach: _token, externalSize: 128 * 1024);
  }
  static final _finalizer = NativeFinalizer(Native.addressOf(gt_txt_close));
  final _token = Object();
  Pointer<Void> _handle;
  String get sourceDigest => withNativeResult(
    (output) => gt_txt_hash_result(_handle, output),
    hexDigest,
  );
  T _feed<T>(List<int> bytes, bool finish, T Function(Uint8List) read) {
    if (_handle == nullptr) throw StateError('TXT 扫描已关闭');
    return withNativeInput(
      bytes,
      (input, length) => withNativeResult(
        (output) => gt_txt_feed(_handle, input, length, finish ? 1 : 0, output),
        read,
      ),
    );
  }

  List<NativeTxtLine> feed(List<int> bytes, {bool finish = false}) =>
      _feed(bytes, finish, (bytes) {
        final data = ByteData.sublistView(bytes);
        final lines = <NativeTxtLine>[];
        var at = 0;
        while (at < bytes.length) {
          final start = data.getUint64(at, Endian.little),
              end = data.getUint64(at + 8, Endian.little);
          final raw = data.getUint32(at + 16, Endian.little),
              length = data.getUint32(at + 20, Endian.little);
          final units = data.getUint32(at + 24, Endian.little);
          at += 28;
          final text = nativeText(Uint8List.sublistView(bytes, at, at + raw));
          at += raw;
          final normalized = length == 0xffffffff
              ? text
              : nativeText(Uint8List.sublistView(bytes, at, at + length));
          if (length != 0xffffffff) at += length;
          if (normalized.length != units) {
            throw StateError('Rust UTF-16 长度不一致');
          }
          lines.add(NativeTxtLine(start, end, text, normalized));
        }
        return lines;
      });

  /// 正文和分节扫描只需要规范化文字。原行仅在空白判定有疑义时解码。
  List<String> feedParagraphs(
    List<int> bytes, {
    required bool Function(String) isBlankLine,
    bool finish = false,
  }) => feedParagraphRanges(
    bytes,
    isBlankLine: isBlankLine,
    finish: finish,
    convert: (text, _) => text,
  );

  List<T> feedParagraphRanges<T>(
    List<int> bytes, {
    required bool Function(String) isBlankLine,
    required T Function(String text, int byteOffset) convert,
    bool finish = false,
  }) => _feed(bytes, finish, (bytes) {
    final data = ByteData.sublistView(bytes);
    final paragraphs = <T>[];
    var at = 0;
    while (at < bytes.length) {
      final row = at;
      final rawStart = at + 28;
      final rawEnd = rawStart + data.getUint32(at + 16, Endian.little);
      final length = data.getUint32(at + 20, Endian.little);
      final units = data.getUint32(at + 24, Endian.little);
      final reuse = length == 0xffffffff;
      at = reuse ? rawEnd : rawEnd + length;
      if (units == 0) continue;
      final text = nativeText(
        Uint8List.sublistView(bytes, reuse ? rawStart : rawEnd, at),
      );
      if (text.length != units) throw StateError('Rust UTF-16 长度不一致');
      // 规范化只移除或替换空白，所以有可见文字时原行也一定有正文。
      if (text.trim().isNotEmpty ||
          !isBlankLine(
            reuse
                ? text
                : nativeText(Uint8List.sublistView(bytes, rawStart, rawEnd)),
          )) {
        paragraphs.add(convert(text, data.getUint64(row, Endian.little)));
      }
    }
    return paragraphs;
  });

  void close() {
    if (_handle != nullptr) {
      _finalizer.detach(_token);
      gt_txt_close(_handle);
      _handle = nullptr;
    }
  }
}

/// Dart keeps the existing book-resource URI rules; Rust owns parsing and conversion.
class NativeHtml implements Finalizable {
  /// Decode the original EPUB bytes in Rust, using the batch BOM rules.
  NativeHtml.bytes(Uint8List source, {bool previewMath = false})
    : _handle = withNativeInput(
        source,
        (p, n) => gt_html_bytes(
          p,
          n,
          (ProcessingFeatures.htmlAllocations ? 1 : 0) | (previewMath ? 2 : 0),
        ),
      ) {
    _finalizer.attach(
      this,
      _handle,
      detach: _token,
      externalSize: source.length * 4,
    );
  }
  NativeHtml(String source)
    : _handle = withNativeInput(
        utf8.encode(source),
        (p, n) =>
            gt_html_options(p, n, ProcessingFeatures.htmlAllocations ? 1 : 0),
      ) {
    _finalizer.attach(
      this,
      _handle,
      detach: _token,
      externalSize: source.length * 4,
    );
  }
  static final _finalizer = NativeFinalizer(Native.addressOf(gt_html_close));
  final _token = Object();
  Pointer<Void> _handle;
  Map<String, dynamic> get references => withNativeResult(
    (o) => gt_html_refs(_handle, o),
    (b) => jsonDecode(utf8.decode(b)) as Map<String, dynamic>,
  );
  Map<String, dynamic> convert(
    Map<String, Object> metadata, {
    bool statisticsOnly = false,
    bool buildTextMap = false,
  }) =>
      jsonDecode(
            _convertJson(
              jsonEncode(metadata),
              (statisticsOnly ? 1 : 0) | (buildTextMap ? 2 : 0),
            ),
          )
          as Map<String, dynamic>;

  String _convertJson(String metadata, int flags) => withNativeInput(
    utf8.encode(metadata),
    (input, length) => withNativeResult(
      (o) => gt_html_convert(_handle, input, length, flags, o),
      (b) => utf8.decode(b),
    ),
  );

  Map<String, dynamic> anchorPositions(Map<String, Object> metadata) =>
      withNativeInput(
        utf8.encode(jsonEncode(metadata)),
        (input, length) => withNativeResult(
          (out) => gt_html_anchor_positions(_handle, input, length, out),
          (bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
        ),
      );
  void close() {
    if (_handle != nullptr) {
      _finalizer.detach(_token);
      gt_html_close(_handle);
      _handle = nullptr;
    }
  }
}

/// Up to four Rayon workers; output follows the original chapter order.
class NativeHtmlBatch implements Finalizable {
  NativeHtmlBatch(List<String> sources)
    : _handle = withNativeInput(
        utf8.encode(jsonEncode(sources)),
        (p, n) => gt_html_batch_options(
          p,
          n,
          ProcessingFeatures.htmlAllocations ? 1 : 0,
        ),
      ) {
    _finalizer.attach(
      this,
      _handle,
      detach: _token,
      externalSize: sources.fold<int>(0, (n, s) => n + s.length * 4),
    );
  }
  NativeHtmlBatch.bytes(List<Uint8List> sources)
    : _handle = withNativeInput(
        _pack(sources),
        (p, n) => gt_html_batch_bytes(
          p,
          n,
          ProcessingFeatures.htmlAllocations ? 1 : 0,
        ),
      ) {
    _finalizer.attach(
      this,
      _handle,
      detach: _token,
      externalSize: sources.fold<int>(0, (n, s) => n + s.length * 4),
    );
  }
  static Uint8List _pack(List<Uint8List> sources) {
    final packet = Uint8List(sources.fold<int>(0, (n, s) => n + 4 + s.length));
    final view = ByteData.sublistView(packet);
    var at = 0;
    for (final source in sources) {
      view.setUint32(at, source.length, Endian.little);
      at += 4;
      packet.setRange(at, at + source.length, source);
      at += source.length;
    }
    return packet;
  }

  static final _finalizer = NativeFinalizer(
    Native.addressOf(gt_html_batch_close),
  );
  final _token = Object();
  Pointer<Void> _handle;
  List<dynamic> get references => withNativeResult(
    (o) => gt_html_batch_refs(_handle, o),
    (b) => jsonDecode(utf8.decode(b)) as List,
  );
  Map<String, dynamic> get timings => withNativeResult(
    (o) => gt_html_batch_timings(_handle, o),
    (b) => jsonDecode(utf8.decode(b)) as Map<String, dynamic>,
  );
  List<dynamic> convert(
    List<Map<String, Object>> metadata, {
    bool statisticsOnly = true,
  }) => withNativeInput(
    utf8.encode(jsonEncode(metadata)),
    (input, length) => withNativeResult(
      (o) => gt_html_batch_convert_flags(
        _handle,
        input,
        length,
        statisticsOnly ? 1 : 0,
        o,
      ),
      (b) => jsonDecode(utf8.decode(b)) as List,
    ),
  );
  void close() {
    if (_handle != nullptr) {
      _finalizer.detach(_token);
      gt_html_batch_close(_handle);
      _handle = nullptr;
    }
  }
}

/// 一次分段阅读最多保留同一章的一份条件样式。输入包含原始样式规则、
/// 全章元素和本次阅读环境，每一项都相同才可以复用。只保存不可变的字符串，
/// 预读传入后台时不必再复制每个节点的计算结果和原生句柄。
final class NativeSectionStyles {
  String? _request;
  String? _response;
  bool _sharedRecords = false;

  /// 最近一次返回的样式是否含有可按对象身份复用的只读记录。
  bool get sharedRecords => _sharedRecords;

  int get retainedCodeUnits =>
      (_request?.length ?? 0) + (_response?.length ?? 0);

  Map<String, dynamic> _decode(String text) {
    final result = jsonDecode(text) as Map<String, dynamic>;
    final records = result.remove('sectionStyles')?['styles'] as List?;
    _sharedRecords = records != null;
    if (records != null) {
      // 仅节点样式是整数引用。字体列表和错误信息仍按原格式传递。
      result.updateAll((key, value) => value is int ? records[value] : value);
    }
    return result;
  }

  Map<String, dynamic> resolve(Map program, Map<String, Object> environment) {
    final input = jsonEncode({
      'compactSectionStyles': true,
      'styleProgram': program,
      'cssEnvironment': environment,
    });
    if (input == _request) {
      return _decode(_response!);
    }
    final native = NativeHtml('<html><body></body></html>');
    try {
      final output = native._convertJson(input, 0);
      final styles = _decode(output);
      // 两个字符串合计最多 512 Ki 个 UTF-16 码元。大章照常计算，不长留整章结果。
      if (styles['cssError'] == null &&
          input.length + output.length <= 512 * 1024) {
        _request = input;
        _response = output;
      }
      return styles;
    } finally {
      native.close();
    }
  }

  void clear() {
    _request = null;
    _response = null;
    _sharedRecords = false;
  }
}
