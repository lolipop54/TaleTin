import 'package:taletin/core/diagnostics/app_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../view_models/reader_view_model.dart';
import '../view_models/reader_settings_view_model.dart';
import '../view_models/pdf_book_provider.dart';
import 'reader_option_autosave.dart';
import 'reader_panel_motion.dart';
import 'reader_sheet.dart';
import 'reader_toolbar.dart';
import 'reader_control_theme.dart';
import 'reader_desktop_layout.dart';
import 'reader_desktop_region.dart';

/// 音色、定时和字体使用同一个上滑位置；根导航只负责当前子层的返回。
Future<T?> showReaderOption<T>(
  BuildContext context,
  WidgetRef ref,
  WidgetBuilder builder, {
  String? bookId,
  bool shrinkWrap = false,
  bool useDefaultSurface = true,
}) async {
  final region = DesktopReaderRegion.of(context)?.options;
  final navigator =
      region?.key.currentState ?? Navigator.of(context, rootNavigator: true);
  final container = ProviderScope.containerOf(context);
  final vm = container.read(readerProvider.notifier);
  final parent = container.read(readerProvider).panel;
  final reduced = MediaQuery.disableAnimationsOf(context);
  final desktop = readerUsesDesktopPanels;
  ReaderPanel? nextPanel;
  var restored = false;
  late final ReaderOptionController controller;
  controller = ReaderOptionController((next) async {
    if (next != null && bookId != null) {
      try {
        await prepareReaderPanel(navigator.context, container, bookId, next);
      } catch (appError, appStack) {
        AppErrors.report(appError, appStack, operation: '切换阅读面板失败');
        vm.showNotice('面板准备失败，请重试');
        return;
      }
    }
    nextPanel = next;
    controller.allowPop();
    navigator.pop();
  });
  Future<bool> Function()? closeFromSidebar;
  vm.coverPanel();
  try {
    if (!reduced) await Future<void>.delayed(readerPanelHandoffDuration);
    if (!navigator.mounted || container.read(readerProvider).panel != parent) {
      return null;
    }
    final route = PageRouteBuilder<T>(
      opaque: false,
      transitionDuration: reduced ? Duration.zero : readerPanelEnterDuration,
      reverseTransitionDuration: reduced
          ? Duration.zero
          : readerPanelExitDuration,
      pageBuilder: (context, animation, _) => UncontrolledProviderScope(
        container: container,
        child: ReaderControlTheme(
          bookId: bookId,
          child: ReaderOptionScope(
            controller: controller,
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => PopScope(
                canPop: controller.canPop,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) controller.back();
                },
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      bottom: desktop ? 0 : readerPanelBottom(context),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: controller.close,
                        child: ColoredBox(
                          color: desktop
                              ? Colors.transparent
                              : ReaderSheet.scrimOf(context),
                        ),
                      ),
                    ),
                    ReaderPanelViewport(
                      child: FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position:
                              Tween(
                                begin: desktop
                                    ? const Offset(.06, 0)
                                    : const Offset(0, 1),
                                end: Offset.zero,
                              ).animate(
                                CurvedAnimation(
                                  parent: animation,
                                  curve: Curves.easeOutCubic,
                                  reverseCurve: Curves.easeInCubic,
                                ),
                              ),
                          child: Builder(
                            builder: (context) {
                              final panel = shrinkWrap
                                  ? builder(context)
                                  : SizedBox(
                                      height:
                                          MediaQuery.sizeOf(context).height *
                                          (desktop ? 1 : .78),
                                      child: builder(context),
                                    );
                              return useDefaultSurface
                                  ? ReaderPanelSurface(child: panel)
                                  : panel;
                            },
                          ),
                        ),
                      ),
                    ),
                    if (bookId != null)
                      Positioned(
                        left: desktop ? null : 0,
                        right: desktop ? 12 : 0,
                        top: desktop ? 0 : null,
                        bottom: desktop ? null : 0,
                        child: Consumer(
                          builder: (context, ref, _) {
                            final theme = ref
                                .watch(readerSettingsProvider(bookId))
                                .value!
                                .theme;
                            final toolbar = ReaderToolbar(
                              showListening: ref.watch(
                                textToolsProvider(bookId),
                              ),
                              theme: theme,
                              blocked: parent,
                              selected: parent,
                              onSelect: controller.busy
                                  ? null
                                  : controller.close,
                            );
                            if (desktop) {
                              return SafeArea(
                                left: false,
                                right: true,
                                bottom: false,
                                child: SizedBox(
                                  // 工具栏和顶栏内区对齐，顶栏底部的分隔线不参与居中。
                                  height:
                                      readerDesktopHeaderHeight -
                                      readerDesktopHeaderBottomBorder,
                                  child: Center(
                                    widthFactor: 1,
                                    child: ColoredBox(
                                      color: theme.background,
                                      child: toolbar,
                                    ),
                                  ),
                                ),
                              );
                            }
                            return ColoredBox(
                              color: theme.background,
                              child: SafeArea(
                                top: false,
                                maintainBottomViewPadding: true,
                                child: toolbar,
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (region != null && identical(region.key.currentState, navigator)) {
      closeFromSidebar = () async {
        await controller.close();
        if (!controller.canPop) return false;
        await route.completed;
        return true;
      };
      region.finish = closeFromSidebar;
    }
    final result = await navigator.push(route);
    // 子层退出约 80% 时在其下方恢复父层，剩余退出与父层进入重叠。
    if (!reduced) await Future<void>.delayed(readerPanelHandoffDuration);
    if (navigator.mounted) {
      if (nextPanel != null) {
        vm.openPanel(nextPanel!);
      } else if (container.read(readerProvider).panel == parent) {
        vm.revealPanel();
      }
      restored = true;
    }
    await route.completed;
    return result;
  } finally {
    if (region != null && identical(region.finish, closeFromSidebar)) {
      region.finish = null;
    }
    controller.dispose();
    if (!restored && navigator.mounted && nextPanel != null) {
      vm.openPanel(nextPanel!);
    } else if (!restored &&
        navigator.mounted &&
        container.read(readerProvider).panel == parent) {
      vm.revealPanel();
    }
  }
}
