import 'package:flutter/services.dart';

class UpdateInstaller {
  static const _channel = MethodChannel('gtreader/update_installer');

  Future<String?> install(String name) =>
      _channel.invokeMethod<String>('install', {'name': name});
  Future<bool> requestSource() async =>
      await _channel.invokeMethod<bool>('requestSource') ?? false;
}
