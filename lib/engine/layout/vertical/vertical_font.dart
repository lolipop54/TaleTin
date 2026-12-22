import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:vertical_native/vertical_native.dart';

import '../../../platform/channels/preset_fonts.dart';
import '../../../platform/channels/reading_fonts.dart';
import 'vertical_page.dart';

typedef VerticalInkKey = (int, int, int, int, int, double, String);

class VerticalFont {
  VerticalFont(this.native, {String? family, this._weight = 400})
    : _family = family,
      _tried = {?family} {
    // 未读完的长章在阅读器被整体销毁时也要释放字体。
    _release.attach(this, native, detach: this);
  }
  static final _release = Finalizer<NativeVerticalFont>((font) => font.close());
  final String? _family;
  final int _weight;
  final Set<String> _tried;
  final _bookFaces = <(String, int), VerticalFont?>{};
  VerticalFont? publication(String family, Uint8List bytes, int weight) =>
      _bookFaces.putIfAbsent((family, weight), () {
        final face = NativeVerticalFont.open(bytes, weight: weight);
        if (face == null) return null;
        return VerticalFont(face, family: family, weight: weight)
          .._readerFallback = this;
      });
  VerticalFont? _readerFallback;
  final _backups = <VerticalFont>[];
  String? _pending;
  static final _han = RegExp(r'\p{Unified_Ideograph}', unicode: true);
  static final _supplement = RegExp(r'[\u{20000}-\u{323af}]', unicode: true);

  // 只在主字体真的缺字时申请另一套字库。补字也按整簇塑形，不能拆开异体选择符。
  VerticalFont? fallbackFor(String text, String language) {
    if (_readerFallback case final fallback?) return fallback;
    for (final face in _backups) {
      final glyphs = face.native.shape(text, language);
      if (glyphs.isNotEmpty && glyphs.every((g) => g.id != 0)) return face;
    }
    if (!_tried.contains(_fallback)) {
      _pending ??= _fallback;
    } else if (_han.hasMatch(text)) {
      // 仅为缺失的汉字读取系统补字文件。没有该文件时交给 Flutter 的系统回退。
      final windows = Platform.environment['WINDIR'];
      final extended = _supplement.hasMatch(text);
      final candidates = [
        if (Platform.isWindows && windows != null)
          '$windows/Fonts/${extended ? 'simsunb.ttf' : 'simsun.ttc'}',
        if (Platform.isAndroid) ...[
          // 部分设备另带扩展区字库。只读本机已有文件，不依赖机型或打包系统字体。
          if (extended) '/system/fonts/MiSansL3.otf',
          '/system/fonts/NotoSansCJK-Regular.ttc',
        ],
      ];
      _pending ??= candidates
          .where((path) => !_tried.contains(path))
          .firstOrNull;
    }
    return null;
  }

  bool get needsFallback => _pending != null;

  Future<void> loadPending() async {
    final id = _pending!;
    _pending = null;
    _tried.add(id);
    final backup = await _open(id, _weight, systemFile: id != _fallback);
    if (backup != null) _backups.add(backup);
  }

  final NativeVerticalFont native;
  final _outlines = <int, Path>{};
  // 同一字在不同上下文里可能有不同的替代字形和位置。缓存塑形后的结果，
  // 不用单字查表替代整串塑形。标点另外区分地区。
  final _inks = <VerticalInkKey, VerticalOutlineInk>{};
  VerticalInkKey inkKey(VerticalGlyph glyph, double size, String region) => (
    glyph.id,
    glyph.offsetX,
    glyph.offsetY,
    glyph.advanceX,
    glyph.advanceY,
    size,
    region,
  );
  VerticalOutlineInk? cachedInk(VerticalInkKey key) => _inks[key];
  VerticalOutlineInk rememberInk(VerticalInkKey key, VerticalOutlineInk ink) {
    if (_inks.length >= 4096) _inks.remove(_inks.keys.first);
    return _inks[key] = ink;
  }

  static const _fallback = 'gt-preset-lxgwwenkai';

  static Future<VerticalFont?> load(String? family, int weight) async {
    // Use the selected file when Flutter exposes it. For generic font names,
    // use the application's available CJK fallback with vertical tables.
    for (final id in {?family, _fallback, ?ReadingFonts.resolve(null)}) {
      final font = await _open(id, weight);
      if (font != null) return font;
    }
    return null;
  }

  static Future<VerticalFont?> _open(
    String id,
    int weight, {
    bool systemFile = false,
  }) async {
    // 系统补字库可达几十 MB，映射文件可以避免整份读进 Dart 又跨 FFI 复制两次。
    if (systemFile) {
      final font = NativeVerticalFont.openFile(id, weight: weight);
      return font == null
          ? null
          : VerticalFont(font, family: id, weight: weight);
    }
    // 只对随安装包一起发布的补字字体使用映射。用户字体和书内字体仍按原生命周期读取。
    if (id == _fallback && PresetFonts.included) {
      NativeVerticalFont? mapped;
      if (Platform.isAndroid) {
        final region = await ReadingFonts.presetRegion(id);
        if (region != null) {
          mapped = NativeVerticalFont.openRegion(
            region.path,
            region.start,
            region.length,
            weight,
          );
        }
      } else if (Platform.isWindows) {
        final file = Uri.encodeComponent(PresetFonts.families[id]!.file);
        final dir = File(Platform.resolvedExecutable).parent.path;
        mapped = NativeVerticalFont.openFile(
          '$dir/data/flutter_assets/${PresetFonts.root}$file',
          weight: weight,
        );
      }
      if (mapped != null) {
        return VerticalFont(mapped, family: id, weight: weight);
      }
    }
    Uint8List? bytes;
    try {
      bytes = await ReadingFonts.bytes(id);
    } on FlutterError {
      return null;
    } on Exception {
      return null;
    }
    if (bytes == null) return null;
    final font = NativeVerticalFont.open(bytes, weight: weight);
    return font == null ? null : VerticalFont(font, family: id, weight: weight);
  }

  Path outline(int id) {
    final cached = _outlines.remove(id);
    if (cached != null) {
      _outlines[id] = cached;
      return cached;
    }
    final path = Path();
    for (final point in native.outline(id)) {
      switch (point.op) {
        case 0:
          path.moveTo(point.x1, point.y1);
        case 1:
          path.lineTo(point.x1, point.y1);
        case 2:
          path.quadraticBezierTo(point.x1, point.y1, point.x2, point.y2);
        case 3:
          path.cubicTo(
            point.x1,
            point.y1,
            point.x2,
            point.y2,
            point.x3,
            point.y3,
          );
        case 4:
          path.close();
      }
    }
    _outlines[id] = path;
    if (_outlines.length > 4096) _outlines.remove(_outlines.keys.first);
    return path;
  }

  /// 清空随分段变化的字形和补字，不关闭当前主字体。
  void clearChapter() {
    for (final face in _bookFaces.values) {
      face?.close();
    }
    _bookFaces.clear();
    for (final backup in _backups) {
      backup.close();
    }
    _backups.clear();
    _tried
      ..clear()
      ..addAll({?_family});
    _pending = null;
    _inks.clear();
    _outlines.clear();
  }

  void close() {
    clearChapter();
    _release.detach(this);
    native.close();
  }
}

/// 后台逐章串行计页时只留一份主字体。书内字体、补字和位置数据随章节释放。
/// 不向前台共享原生对象。工作结束或换字体时立即关闭旧句柄。
class VerticalCountFont {
  VerticalFont? _font;
  (String?, int, int)? _key;

  Future<VerticalFont?> load(String? family, int weight) async {
    final key = (family, weight, ReadingFonts.environmentRevision);
    if (_font != null && _key == key) return _font;
    close();
    _key = key;
    return _font = await VerticalFont.load(family, weight);
  }

  void finishChapter() => _font?.clearChapter();

  void close() {
    _font?.close();
    _font = null;
  }
}
