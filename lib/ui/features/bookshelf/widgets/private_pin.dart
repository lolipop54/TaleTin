import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart' show FButtonData, FTappableVariant;

import '../../../../app/di/book_group_providers.dart';
import '../../../../data/repositories/private_password.dart';
import '../../../../platform/channels/private_auth.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_icon.dart';

Future<bool> verifyPrivate(
  BuildContext context,
  WidgetRef ref,
  String name, {
  Map<String, dynamic>? saved,
}) async {
  final password = ref.read(privatePasswordProvider);
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        useSafeArea: false,
        builder: (ctx) => PrivatePin(
          name: name,
          password: password,
          saved: saved,
          active: () => ModalRoute.of(ctx)?.isCurrent == true,
          onResult: (ok) => Navigator.pop(ctx, ok),
        ),
      ) ==
      true;
}

/// 首次确认、解锁和找回共用同一个键盘，切换步骤时不重建路由。
class PrivatePin extends StatefulWidget {
  const PrivatePin({
    super.key,
    required this.name,
    required this.password,
    required this.onResult,
    this.saved,
    this.active,
  });
  final bool Function()? active;
  final Map<String, dynamic>? saved;
  final String name;
  final PrivatePassword password;
  final ValueChanged<bool> onResult;
  @override
  State<PrivatePin> createState() => _PrivatePinState();
}

class _PrivatePinState extends State<PrivatePin>
    with SingleTickerProviderStateMixin {
  late final shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  static const offsets = [0.0, -7.0, 6.0, -4.0, 2.0, 0.0];
  String digits = '', error = '';
  String? first;
  Map<String, dynamic>? data;
  bool ready = false,
      trusted = false,
      bio = false,
      reset = false,
      busy = false,
      closed = false;
  int generation = 0;
  late final AppLifecycleListener lifecycle;
  bool get unlocking => data != null && !reset;
  bool get current => mounted && !closed && (widget.active?.call() ?? true);
  bool systemPrompt = false;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onHide: () {
        // 锁屏凭据页面本身可能令 Activity 进入后台。
        if (systemPrompt || !mounted || closed) return;
        generation++;
        shake.reset();
        setState(() {
          digits = '';
          first = null;
          reset = false;
          error = '';
          busy = false;
        });
      },
    );
    _init();
  }

  Future<void> _init() async {
    try {
      final password = widget.password;
      data = widget.saved ?? await password.read();
      if (data != null) {
        trusted =
            widget.saved == null &&
            await password.trusted(data!['salt'] as String);
        bio =
            trusted &&
            defaultTargetPlatform == TargetPlatform.android &&
            await PrivateAuth.request('available');
      }
      if (current) setState(() => ready = true);
    } catch (_) {
      if (current) setState(() => error = '密码读取失败，请返回重试');
    }
  }

  @override
  void dispose() {
    lifecycle.dispose();
    shake.dispose();
    super.dispose();
  }

  void finish(bool ok) {
    if (!current) return;
    closed = true;
    widget.onResult(ok);
  }

  Future<void> system(bool recover) async {
    if (busy || !current) return;
    if (!trusted) {
      setState(() => error = '请先用原分组密码解锁一次');
      return;
    }
    setState(() {
      busy = true;
      error = '';
    });
    systemPrompt = true;
    final success = await PrivateAuth.request(
      recover ? 'recover' : 'biometric',
    );
    systemPrompt = false;
    if (!current) return;
    if (!success) {
      setState(() {
        busy = false;
        error = '未通过系统验证';
      });
      return;
    }
    if (!recover) {
      finish(true);
      return;
    }
    setState(() {
      busy = false;
      reset = true;
      digits = '';
    });
  }

  Future<void> input(String key) async {
    if (!ready || busy || !current) return;
    if (key == 'back') {
      if (digits.isNotEmpty) {
        setState(() => digits = digits.substring(0, digits.length - 1));
      }
      return;
    }
    final password = widget.password;
    final wait = unlocking ? password.remaining(data!) : 0;
    if (wait > 0) {
      setState(() => error = '请在 $wait 秒后重试');
      return;
    }
    setState(() {
      error = '';
      digits += key;
    });
    if (digits.length != 6) return;
    if (!unlocking && first == null) {
      setState(() {
        first = digits;
        digits = '';
      });
      return;
    }
    final request = generation;
    bool valid() => current && generation == request;
    setState(() => busy = true);
    try {
      final ok = widget.saved != null
          ? await password.hash(digits, data!['salt'] as String) ==
                data!['hash']
          : unlocking
          ? await password.verify(digits, data!, valid)
          : first == digits &&
                await password.set(
                  digits,
                  previousSalt: data?['salt'] as String?,
                  current: valid,
                );
      if (!valid()) return;
      if (ok) {
        finish(true);
        return;
      }
      setState(() => error = unlocking ? '密码错误，请重试' : '两次密码不一致，请重新输入');
      if (!mounted) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } else {
        await shake.forward(from: 0);
      }
    } catch (_) {
      if (valid()) setState(() => error = '密码验证未完成，请重试');
    } finally {
      if (valid()) {
        setState(() {
          digits = '';
          busy = false;
        });
      }
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      finish(false);
    } else if (key == LogicalKeyboardKey.backspace) {
      input('back');
    } else {
      final value = event.character ?? key.keyLabel;
      if (!RegExp(r'^[0-9]$').hasMatch(value)) return KeyEventResult.ignored;
      input(value);
    }
    return KeyEventResult.handled;
  }

  Widget dots(GtColors c) {
    final bad = digits.length == 6 && error.isNotEmpty;
    return AnimatedBuilder(
      animation: shake,
      builder: (ctx, child) {
        final v = shake.value * 5, i = math.min(4, v.floor());
        final x = offsets[i] + (offsets[i + 1] - offsets[i]) * (v - i);
        return Transform.translate(
          key: const ValueKey('private-dots'),
          offset: Offset(x, 0),
          child: child,
        );
      },
      child: Semantics(
        label: '已输入 ${digits.length} 位',
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 21,
          children: [
            for (int i = 0; i < 6; i++)
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: i < digits.length
                      ? null
                      : Border.all(color: c.textSecondary),
                  color: i >= digits.length
                      ? null
                      : bad
                      ? const Color(0xffb75a49)
                      : c.actionPrimary,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget pad(GtColors c, double h) {
    const radius = BorderRadius.all(Radius.circular(17));
    // 深色键面已经接近黑色，沿用浅色的比例会看不出按压。
    final dark = Theme.of(context).brightness == Brightness.dark;
    final shade = Colors.black.withValues(alpha: dark ? .66 : .10);
    final digitFace = BoxDecoration(
      color: c.surface,
      borderRadius: radius,
      boxShadow: const [
        BoxShadow(
          color: Color(0x09000000),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
      ],
    );
    final pressedDigit = digitFace.copyWith(
      color: Color.alphaBlend(shade, c.surface),
    );
    final pressedBack = BoxDecoration(
      color: Color.alphaBlend(shade, c.canvas),
      borderRadius: radius,
    );

    Widget button(String value) {
      final back = value == 'back', forgot = value == 'forgot';
      if (forgot && (!unlocking || widget.saved != null)) {
        return const SizedBox.shrink();
      }
      final normal = back || forgot ? null : digitFace;
      final pressed = back ? pressedBack : pressedDigit;
      final label = back
          ? Semantics(
              label: '退格',
              child: GtIcon(GtIcons.backspace, color: c.textPrimary),
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                forgot ? '忘记密码' : value,
                style: TextStyle(
                  fontSize: forgot ? 14 : 24,
                  color: forgot ? c.actionPrimary : c.textPrimary,
                ),
              ),
            );
      return GtButton.raw(
        key: ValueKey('private-key-$value'),
        onPressed: forgot ? () => system(true) : () => input(value),
        immediatePressFeedback: !forgot,
        borderRadius: radius,
        child: Builder(
          builder: (context) {
            // 只让当前键面跟随按钮状态；忘记密码始终是无底色的文字。
            final isPressed =
                !forgot &&
                FButtonData.of(context).variants
                    .contains(FTappableVariant.pressed);
            return Container(
              alignment: Alignment.center,
              height: h,
              decoration: isPressed ? pressed : normal,
              child: label,
            );
          },
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
          ['forgot', '0', 'back'],
        ])
          Row(
            spacing: 11,
            children: [for (final value in row) Expanded(child: button(value))],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    final desktop = defaultTargetPlatform == TargetPlatform.windows;
    final page = Material(
      color: c.canvas,
      child: SafeArea(
        child: Focus(
          autofocus: true,
          onKeyEvent: _key,
          child: Column(
            children: [
              SizedBox(
                width: double.infinity,
                height: 60,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned(
                      left: 10,
                      child: Semantics(
                        label: '返回',
                        child: GtButton.raw(
                          onPressed: () => finish(false),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: GtIcon(
                              GtIcons.arrowBack,
                              size: 21,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 60),
                      child: Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 16, color: c.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
              if (!ready)
                Text(error, style: TextStyle(color: c.danger))
              else
                Expanded(
                  child: LayoutBuilder(
                    builder: (ctx, box) {
                      final compact = desktop || box.maxHeight < 630;
                      final size = compact ? 62.0 : 88.0;
                      final h = ((box.maxHeight - (compact ? 300 : 430)) / 4)
                          .clamp(45.0, 62.0);
                      final head = Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(height: compact ? 10 : 52),
                          Stack(
                            children: [
                              CircleAvatar(
                                radius: size / 2,
                                backgroundColor: c.actionPrimary.withValues(
                                  alpha: .09,
                                ),
                                child: GtIcon(
                                  GtIcons.groupLock,
                                  size: size * .48,
                                  color: c.actionPrimary,
                                ),
                              ),
                              Positioned(
                                right: 3,
                                top: 3,
                                child: Container(
                                  width: 18,
                                  height: 18,
                                  decoration: BoxDecoration(
                                    color: const Color(0xffe6ad8a),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      width: 3,
                                      color: c.canvas,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: compact ? 14 : 24),
                          Text(
                            unlocking
                                ? '输入 6 位密码'
                                : first != null
                                ? '再次输入密码'
                                : reset
                                ? '设置新密码'
                                : '设置 6 位密码',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                          SizedBox(height: compact ? 20 : 32),
                          dots(c),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 30,
                            child: Text(
                              error,
                              style: TextStyle(fontSize: 13, color: c.danger),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          SizedBox(
                            height: 44,
                            child: unlocking && bio
                                ? GtButton.raw(
                                    onPressed: () => system(false),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      spacing: 5,
                                      children: [
                                        GtIcon(
                                          GtIcons.biometric,
                                          size: 20,
                                          color: c.actionPrimary,
                                        ),
                                        Text(
                                          '生物识别',
                                          style: TextStyle(
                                            color: c.actionPrimary,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                : null,
                          ),
                        ],
                      );
                      final keyboard = Padding(
                        padding: EdgeInsets.fromLTRB(
                          23,
                          10,
                          23,
                          compact ? 20 : 32,
                        ),
                        child: pad(c, h),
                      );
                      if (box.maxWidth > 620 && box.maxHeight < 490) {
                        return SingleChildScrollView(
                          child: Row(
                            children: [
                              Expanded(child: head),
                              Expanded(child: keyboard),
                            ],
                          ),
                        );
                      }
                      return SingleChildScrollView(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: box.maxHeight),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              head,
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 450,
                                ),
                                child: keyboard,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return desktop
        ? Dialog(
            insetPadding: const EdgeInsets.all(12),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(23),
            ),
            child: SizedBox(width: 414, height: 610, child: page),
          )
        : page;
  }
}
