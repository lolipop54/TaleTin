import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../platform/channels/reading_window.dart';
import '../../../../platform/channels/windows_app_information.dart';

/// 从正在运行的包或 EXE 读版本，设置入口等待版本准备好再打开。
final appInformationProvider = FutureProvider.autoDispose<Map<String, Object?>>(
  (ref) async => Platform.isWindows
      ? windowsAppInformation(Platform.resolvedExecutable)
      : (await ReadingWindow.channel.invokeMapMethod<String, Object?>(
          'appInfo',
        ))!,
);
