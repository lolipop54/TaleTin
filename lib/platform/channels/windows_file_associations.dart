import 'package:flutter/services.dart';

import '../../domain/models/book.dart';

/// 每次读取系统的有效关联，不把默认状态存进应用偏好或书库备份。
class WindowsFileAssociations {
  WindowsFileAssociations._(this.portable, this.registered, this.defaults);

  static const channel = MethodChannel('taletin/file_associations');

  final bool portable;
  final bool registered;
  final Set<BookFormat> defaults;

  static Future<WindowsFileAssociations> read({bool? register}) async {
    final method = switch (register) {
      null => 'query',
      true => 'register',
      false => 'unregister',
    };
    final values = await channel.invokeMapMethod<String, bool>(method);
    if (values == null) throw PlatformException(code: 'query');
    return WindowsFileAssociations._(
      values['portable'] == true,
      values['registered'] == true,
      {
        for (final format in BookFormat.values)
          if (values[format.code] == true) format,
      },
    );
  }

  static Future<void> openSettings() => channel.invokeMethod<void>('settings');
}
