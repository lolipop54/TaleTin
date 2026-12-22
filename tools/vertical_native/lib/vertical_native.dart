// SPDX-License-Identifier: GPL-3.0-only
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/third_party/vertical.g.dart' as api;

typedef VerticalGlyph = ({
  int id,
  int cluster,
  int advanceX,
  int advanceY,
  int offsetX,
  int offsetY,
});
typedef VerticalPathPoint = ({
  int op,
  double x1,
  double y1,
  double x2,
  double y2,
  double x3,
  double y3,
});

class NativeVerticalFont {
  NativeVerticalFont._(this._font) : unitsPerEm = api.tv_font_units(_font);

  final Pointer<api.TvFont> _font;
  final int unitsPerEm;

  static NativeVerticalFont? open(
    Uint8List bytes, {
    int face = 0,
    int weight = 400,
  }) {
    if (bytes.isEmpty) return null;
    final source = calloc<Uint8>(bytes.length);
    try {
      source.asTypedList(bytes.length).setAll(0, bytes);
      final font = api.tv_font_open(
        source,
        bytes.length,
        face,
        weight.toDouble(),
      );
      return font == nullptr ? null : NativeVerticalFont._(font);
    } finally {
      calloc.free(source);
    }
  }

  /// 打开只读文件中的一份完整字体。HarfBuzz 持有映射直到最后一个字体释放。
  static NativeVerticalFont? openRegion(
    String path,
    int start,
    int length,
    int weight,
  ) {
    if (start < 0 || length <= 0 || start + length > 0xffffffff) return null;
    final name = path.toNativeUtf8(allocator: calloc);
    try {
      final font = api.tv_font_open_region(
        name.cast(),
        start,
        length,
        weight.toDouble(),
      );
      return font == nullptr ? null : NativeVerticalFont._(font);
    } finally {
      calloc.free(name);
    }
  }

  /// Only for complete files. Compressed assets still use [open].
  static NativeVerticalFont? openFile(
    String path, {
    int face = 0,
    int weight = 400,
  }) {
    final name = path.toNativeUtf8(allocator: calloc);
    try {
      final font = api.tv_font_open_file(name.cast(), face, weight.toDouble());
      return font == nullptr ? null : NativeVerticalFont._(font);
    } finally {
      calloc.free(name);
    }
  }

  List<VerticalGlyph> shape(String text, String language) {
    final input = calloc<Uint16>(text.length);
    final locale = language.toNativeUtf8(allocator: calloc);
    try {
      input.asTypedList(text.length).setAll(0, text.codeUnits);
      final result = api.tv_shape(_font, input, text.length, locale.cast());
      try {
        final glyphs = api.tv_glyphs(result);
        return List.generate(api.tv_glyph_count(result), (i) {
          final glyph = glyphs[i];
          return (
            id: glyph.id,
            cluster: glyph.cluster,
            advanceX: glyph.advance_x,
            advanceY: glyph.advance_y,
            offsetX: glyph.offset_x,
            offsetY: glyph.offset_y,
          );
        }, growable: false);
      } finally {
        api.tv_shape_close(result);
      }
    } finally {
      calloc.free(input);
      calloc.free(locale);
    }
  }

  List<VerticalPathPoint> outline(int glyph) {
    final outline = api.tv_outline(_font, glyph);
    try {
      final points = api.tv_outline_points(outline);
      return List.generate(api.tv_outline_count(outline), (i) {
        final point = points[i];
        return (
          op: point.operation,
          x1: point.x1,
          y1: point.y1,
          x2: point.x2,
          y2: point.y2,
          x3: point.x3,
          y3: point.y3,
        );
      }, growable: false);
    } finally {
      api.tv_outline_close(outline);
    }
  }

  void close() => api.tv_font_close(_font);
}
