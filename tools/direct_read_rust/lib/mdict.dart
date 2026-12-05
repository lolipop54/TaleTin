import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'native_buffer.dart';
import 'src/third_party/scan.g.dart';

// Each operation closes the dictionary and its resource views before returning.
// Call from a worker isolate so record inflation cannot block reader gestures.
Uint8List readMdict(
  String path,
  String operation, [
  String key = '',
  String? index,
]) => using((arena) {
  final status = arena<Uint32>();
  Pointer<Void> handle = nullptr;
  try {
    return withNativeInput(
      utf8.encode(
        jsonEncode({'path': path, 'op': operation, 'index': index, 'key': key}),
      ),
      (input, length) => withNativeResult(
        (out) => handle = gt_mdict_read(input, length, out, status),
        (bytes) {
          if (status.value != 0) throw FormatException(nativeText(bytes));
          return Uint8List.fromList(bytes);
        },
      ),
    );
  } finally {
    if (handle != nullptr) gt_mdict_close(handle);
  }
});
