import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../domain/models/book_group.dart';
import '../platform/channels/private_auth.dart';
import '../ui/core/theme/gt_tokens.dart';
import '../ui/features/bookshelf/view_models/bookshelf_view_model.dart';
import '../ui/features/bookshelf/view_models/visible_shelf_books.dart';
import '../ui/features/bookshelf/widgets/private_pin.dart';
import 'di/book_group_providers.dart';
import 'router/app_router.dart';

/// 放在根导航上方，同时覆盖正文和已弹出的对话框。短暂失焦不触发锁定。
class PrivateCurtain extends ConsumerStatefulWidget {
  const PrivateCurtain({super.key, required this.router, required this.child});
  final GoRouter router;
  final Widget child;
  @override
  ConsumerState<PrivateCurtain> createState() => _PrivateCurtainState();
}

class _PrivateCurtainState extends ConsumerState<PrivateCurtain>
    with WidgetsBindingObserver {
  bool leaving = false;
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    lifecycle = AppLifecycleListener(onHide: _lock);
    PrivateAuth.channel.setMethodCallHandler((call) async {
      if (call.method == 'lock') _lock();
    });
  }

  void _lock() {
    if (mounted && ref.read(bookshelfProvider).privateOpen) {
      ref.read(bookshelfProvider.notifier).lockPrivate();
    }
  }

  @override
  Future<bool> didPopRoute() async {
    if (leaving) return true;
    if (!ref.read(bookshelfProvider).locked) return false;
    unawaited(_finish(false));
    return true;
  }

  Future<void> _finish(bool success) async {
    if (leaving || !mounted) return;
    final vm = ref.read(bookshelfProvider.notifier);
    if (success) {
      vm.enterPrivate();
      return;
    }
    setState(() => leaving = true);
    final router = widget.router;
    // 先移除含隐私内容的浮层，再等普通书架与返回动画都完成才撤下遮罩。
    final nav = router.routerDelegate.navigatorKey.currentState;
    nav?.popUntil((route) => route.isFirst || route.settings is Page);
    vm.leavePrivate();
    router.go(AppRoutes.shelf);
    await Future.wait([
      ref
          .read(visibleShelfBooksProvider.future)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      Future<void>.delayed(const Duration(milliseconds: 400)),
    ]);
    if (mounted) setState(() => leaving = false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    lifecycle.dispose();
    PrivateAuth.channel.setMethodCallHandler(null);
    PrivateAuth.request('secure', false).ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(bookshelfProvider.select((s) => s.isPrivate), (previous, next) {
      if (next) {
        PrivateAuth.request('secure', true).ignore();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !ref.read(bookshelfProvider).isPrivate) {
            PrivateAuth.request('secure', false).ignore();
          }
        });
      }
    });
    final blocked =
        ref.watch(bookshelfProvider.select((s) => s.locked)) || leaving;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: blocked,
          child: ExcludeSemantics(
            excluding: blocked,
            child: IgnorePointer(ignoring: blocked, child: widget.child),
          ),
        ),
        if (blocked)
          ColoredBox(
            color: context.gtColors.canvas,
            child: leaving
                ? null
                : PrivatePin(
                    name:
                        ref
                            .watch(bookGroupsProvider)
                            .value
                            ?.where((g) => g.isPrivate)
                            .firstOrNull
                            ?.name ??
                        defaultPrivateGroup.name,
                    password: ref.read(privatePasswordProvider),
                    onResult: _finish,
                  ),
          ),
      ],
    );
  }
}
