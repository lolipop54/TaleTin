import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

enum WheelModifier { none, control, other }

/// 切回窗口后，Flutter 的修饰键状态可能要等下一个键盘事件才同步。
WheelModifier readWindowsWheelModifier() {
  bool pressed(VIRTUAL_KEY key) => GetAsyncKeyState(key) & 0x8000 != 0;

  if (pressed(VK_SHIFT) ||
      pressed(VK_MENU) ||
      pressed(VK_LWIN) ||
      pressed(VK_RWIN)) {
    return WheelModifier.other;
  }
  return pressed(VK_CONTROL) ? WheelModifier.control : WheelModifier.none;
}

/// Flutter Windows 用系统的每格滚动行数换算出窗口像素，再交给 Dart。
int? readWindowsWheelStepPixels() {
  final lines = calloc<Uint32>();
  try {
    final result = SystemParametersInfo(
      SPI_GETWHEELSCROLLLINES,
      0,
      lines,
      const SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
    );
    // 按整屏滚动时没有固定的每格行数，沿用每条有效信号一次翻页。
    if (!result.value || lines.value == 0xffffffff || lines.value == 0) {
      return null;
    }
    return lines.value * 100 ~/ 3;
  } finally {
    calloc.free(lines);
  }
}
