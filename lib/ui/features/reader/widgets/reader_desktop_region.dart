import 'package:flutter/widgets.dart';

/// 固定目录与右边已打开的子设置共用同一个保存、关闭入口。
class DesktopOptionNavigation {
  final key = GlobalKey<NavigatorState>();
  Future<bool> Function()? finish;
}

/// 子设置使用右侧阅读区自己的导航层，让左侧固定目录仍能接收输入。
class DesktopReaderRegion extends InheritedWidget {
  const DesktopReaderRegion({
    super.key,
    required this.options,
    required this.bodyFocus,
    required this.pinned,
    required super.child,
  });
  final DesktopOptionNavigation options;
  final FocusNode bodyFocus;
  final bool pinned;
  static DesktopReaderRegion? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopReaderRegion>();
  @override
  bool updateShouldNotify(DesktopReaderRegion old) =>
      options != old.options ||
      bodyFocus != old.bodyFocus ||
      pinned != old.pinned;
}
