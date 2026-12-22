import 'package:flutter/services.dart';

abstract final class PrivateAuth {
  static const channel = MethodChannel('taletin/private');
  static Future<bool> request(String method, [bool? enabled]) async {
    try {
      return await channel.invokeMethod<bool>(method, enabled) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
