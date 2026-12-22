import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

typedef _NativeRead = Int32 Function(
  Pointer<Utf16>,
  Int32,
  Int32,
  Int32,
  Int32,
  Pointer<Uint8>,
);
typedef _Read = int Function(
  Pointer<Utf16>,
  int,
  int,
  int,
  int,
  Pointer<Uint8>,
);

/// 平台返回预乘透明度的 RGBA。手势取消时还没开始解码的区域由显示器丢弃。
Future<Uint8List?> pictureRegion(
  String path,
  int top,
  int bottom,
  int width,
  int height,
) async {
  if (Platform.isWindows) {
    return Isolate.run(() => _windows(path, top, bottom, width, height));
  }
  if (!Platform.isAndroid) return null;
  try {
    return await const MethodChannel('taletin/picture_regions')
        .invokeMethod<Uint8List>('read', {
          'path': path,
          'top': top,
          'bottom': bottom,
          'width': width,
          'height': height,
        });
  } on MissingPluginException {
    return null;
  }
}

Uint8List? _windows(String path, int top, int bottom, int width, int height) {
  final host = DynamicLibrary.executable();
  if (!host.providesSymbol('ReadPictureRegion')) return null;
  final read = host.lookupFunction<_NativeRead, _Read>('ReadPictureRegion');
  final count = width * height * 4;
  final file = path.toNativeUtf16();
  final data = malloc<Uint8>(count);
  try {
    if (read(file, top, bottom, width, height, data) != 1) return null;
    return Uint8List.fromList(data.asTypedList(count));
  } finally {
    malloc.free(file);
    malloc.free(data);
  }
}
