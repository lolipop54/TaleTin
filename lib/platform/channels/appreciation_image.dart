import 'dart:io';

import 'package:flutter/services.dart';

import 'windows_backup_documents.dart';

/// 保存随包的原始 JPEG，不把屏幕上缩小后的赞赏码重新编码。
abstract final class AppreciationImage {
  static const asset = 'assets/appreciation/wechat.jpg';
  static const _channel = MethodChannel('gtreader/appreciation_image');

  static Future<String?> save() async {
    final bytes = Uint8List.sublistView(await rootBundle.load(asset));
    if (Platform.isAndroid) return saveToGallery(bytes);
    return saveAs(WindowsBackupDocuments(), bytes);
  }

  static Future<String?> saveToGallery(Uint8List bytes) =>
      _channel.invokeMethod<String>('save', bytes);

  static Future<String?> saveAs(
    WindowsBackupDocuments documents,
    Uint8List bytes,
  ) async {
    final uri = await documents.create('TaleTin-罐头的微信赞赏码.jpg', 'image/jpeg');
    if (uri == null) return null;
    try {
      await documents.open(uri);
      await documents.write(bytes);
      await documents.finish();
      return Uri.parse(uri).toFilePath();
    } catch (_) {
      await documents.abort(uri);
      rethrow;
    }
  }
}
