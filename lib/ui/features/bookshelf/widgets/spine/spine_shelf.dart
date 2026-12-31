import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../app/di/app_providers.dart';
import '../../../../../core/diagnostics/app_errors.dart';
import '../../../../../domain/models/book.dart';

import '../../../../core/theme/gt_tokens.dart';
import '../../../../core/widgets/book_cover.dart';
import '../../../../core/widgets/book_cover_resources.dart';
import '../../../../core/widgets/cover_art_spec.dart';
import '../../../../core/widgets/frame_fade.dart';
import '../../../../core/widgets/gt_icon.dart';
import '../../view_models/bookshelf_view_model.dart';
import '../book_group_sheet.dart';
import '../book_cover_sheet.dart';
import '../book_details_sheet.dart';
import '../invalid_book_dialog.dart';
import '../shelf_selection_bar.dart';
import 'spine_title.dart';

part 'geometry.dart';
part 'controls.dart';
part 'painting.dart';
part 'paper.dart';
part 'palette.dart';
part 'cover_cache.dart';

class SpineShelf extends ConsumerStatefulWidget {
  const SpineShelf({super.key, required this.books, required this.coverPath});
  final List<Book> books;
  final String? Function(Book) coverPath;
  @override
  ConsumerState<SpineShelf> createState() => _SpineShelfState();
}

class _SpineShelfState extends ConsumerState<SpineShelf>
    with SingleTickerProviderStateMixin
    implements FrameFadeParticipant {
  final marks = SnapshotController(allowSnapshotting: true);
  final offset = ValueNotifier<double>(0);
  double get position => offset.value;
  double start = 0, goal = 0;
  int dragOrigin = 0;
  // 滑动只刷新书本投影和进度指针。跨过半格才更新书目信息与计数。
  void moveTo(double value) {
    final previous = position.round();
    offset.value = value;
    if (previous != value.round()) setState(() {});
  }

  bool dragging = false, menu = false;
  Book? down, focused;
  List<Book> get visible => widget.books;
  Book get current => visible[position.round() % visible.length];
  bool get wide => defaultTargetPlatform == TargetPlatform.windows;
  late final cache = _CoverCache(() {
    if (!mounted || refreshScheduled) return;
    refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      refreshScheduled = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  });
  bool refreshScheduled = false;
  (int, int, int)? prepared;
  @override
  void didUpdateWidget(SpineShelf old) {
    super.didUpdateWidget(old);
    if (identical(old.books, visible)) return;
    final index = position.round() % old.books.length;
    final id = old.books[index].id;
    final next = index < visible.length && visible[index].id == id
        ? index
        : visible.indexWhere((b) => b.id == id);
    if (next != index || visible.length != old.books.length) {
      motion.stop();
      offset.value = goal = (next < 0 ? min(index, visible.length - 1) : next)
          .toDouble();
      dragging = false;
      menu = false;
      focused = null;
    }
    if (menu) focused = current;
    prepared = null;
  }

  @override
  void dispose() {
    motion.dispose();
    offset.dispose();
    marks.dispose();
    cache.dispose();
    super.dispose();
  }

  Future<void> perform(Book target, String action) async {
    if (!menu || focused?.id != target.id || target.id != current.id) return;
    closePanel();
    try {
      final book = await ref.read(bookRepositoryProvider).findById(target.id);
      if (!mounted ||
          book == null ||
          !settled ||
          current.id != target.id ||
          !ref.read(bookshelfProvider).permits(book)) {
        return;
      }
      switch (action) {
        case '分组':
          await showBookGroupSheet(context, ref, books: [book]);
        case '自定义封面':
          await showBookCoverSheet(context, ref, [book]);
        case '书籍详情':
          await showBookDetailsSheet(context, ref, book);
        case '删除':
          await confirmShelfDelete(context, ref, [book]);
      }
    } catch (error, stack) {
      AppErrors.report(error, stack, operation: '书籍操作失败');
    }
  }

  @override
  Widget build(BuildContext context) {
    cache.background = context.gtColors.canvas;
    cache.path = widget.coverPath;
    cache.density = MediaQuery.devicePixelRatioOf(context);
    cache.pixels = (MediaQuery.sizeOf(context).width * .46 * cache.density)
        .round()
        .clamp(256, 576);
    return PopScope(
      canPop: !menu,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && menu) closePanel();
      },
      child: carousel(visible),
    );
  }

  void closePanel() {
    if (menu) {
      setState(() {
        menu = false;
        focused = null;
        down = null;
      });
    }
  }

  void focusBook(Book target) {
    if (!settled || target != current) return;
    setState(() {
      focused = target;
      menu = true;
      down = null;
    });
  }

  Stage? stage;

  @override
  Future<void> prepareForFade() async {
    // 侧面的书可能只画书脊和封底。按实际投影取书，不能只等 Image。
    while (mounted) {
      final scene = stage;
      if (scene == null) return;
      final ready = cache.prepareVisible(scene.shapes);
      if (ready == null) return;
      await ready;
      if (!mounted) return;
      // 取色完成后整排只刷新一次。等待期间窗口或书目改变时，补齐新露出的书。
      setState(() {});
      if (identical(scene, stage)) return;
    }
  }

  late final AnimationController motion = AnimationController(vsync: this)
    ..addListener(() {
      moveTo(
        start + (goal - start) * Curves.easeOutCubic.transform(motion.value),
      );
    });
  bool get settled =>
      !motion.isAnimating &&
      !dragging &&
      !menu &&
      position == position.roundToDouble();
  void go(int index) {
    if (menu || visible.length < 2) return;
    if (position == index && !motion.isAnimating) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      motion.stop();
      moveTo(goal = index.toDouble());
      return;
    }
    down = null;
    start = position;
    goal = index.toDouble();
    motion.duration = Duration(
      milliseconds: (360 + min(410, (goal - start).abs() * 100)).round(),
    );
    motion.forward(from: 0);
  }

  void step(int delta) =>
      go((motion.isAnimating ? goal : position).round() + delta);
  Book? front(Offset point) {
    if (!settled || stage == null) return null;
    for (final b in stage!.shapes) {
      if (b.index == position.round() &&
          b.book == current &&
          b.front.contains(point - stage!.origin)) {
        return b.book;
      }
    }
    return null;
  }

  void tap(Offset point) {
    if (!settled) return;
    for (final s in stage!.shapes.reversed) {
      if (!s.contains(point - stage!.origin)) continue;
      if (s.index != position.round()) {
        go(s.index);
      } else if (front(point) != null) {
        unawaited(openShelfBook(context, ref, s.book));
      }
      break;
    }
  }

  Widget carousel(List<Book> rows) {
    final b = rows[position.round() % rows.length];
    return LayoutBuilder(
      builder: (context, area) {
        final tiny = area.maxHeight < 360;
        final phone = !wide && area.maxWidth < 620;
        final strip = tiny ? (wide ? 74.0 : 104.0) : 126.0;
        if (area.maxHeight < 195) {
          return SingleChildScrollView(
            child: SizedBox(height: 280, child: carousel(rows)),
          );
        }
        return Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  return TweenAnimationBuilder<double>(
                    tween: Tween(end: menu ? 1 : 0),
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    builder: (context, focus, _) => ListenableBuilder(
                      listenable: offset,
                      builder: (context, _) {
                        final scene = stage = Stage(
                          box.biggest,
                          rows,
                          position,
                          focus: focus,
                          phone: phone,
                        );
                        final window = (
                          position.round() % rows.length,
                          scene.shapes.length,
                          cache.pixels,
                        );
                        if (prepared != window) {
                          prepared = window;
                          final ahead = min(32, scene.shapes.length ~/ 2 + 3);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted && window == prepared) {
                              cache.nearby(visible, window.$1, ahead);
                            }
                          });
                        }
                        return Listener(
                          onPointerDown: (e) => down = front(e.localPosition),
                          onPointerCancel: (_) => down = null,
                          onPointerSignal: (e) {
                            if (e is PointerScrollEvent && !menu && !dragging) {
                              final d = e.scrollDelta;
                              step(
                                (d.dx.abs() > d.dy.abs() ? d.dx : d.dy).sign
                                    .toInt(),
                              );
                            }
                          },
                          child: GestureDetector(
                            key: const Key('stage'),
                            behavior: HitTestBehavior.opaque,
                            onHorizontalDragStart: (_) {
                              down = null;
                              motion.stop();
                              dragOrigin = position.round();
                              dragging = true;
                            },
                            onHorizontalDragUpdate: (d) {
                              if (menu || rows.length == 1) return;
                              final next = position - d.delta.dx / scene.step;
                              // 两本时一次甩动只交换一次，避免绕一整圈又回到原书。
                              moveTo(
                                rows.length == 2
                                    ? next
                                          .clamp(dragOrigin - 1, dragOrigin + 1)
                                          .toDouble()
                                    : next,
                              );
                            },
                            onHorizontalDragEnd: (d) {
                              dragging = false;
                              final drift =
                                  (d.velocity.pixelsPerSecond.dx *
                                          .12 /
                                          scene.step)
                                      .clamp(-4, 4);
                              final next = (position - drift).round();
                              go(
                                rows.length == 2
                                    ? next.clamp(dragOrigin - 1, dragOrigin + 1)
                                    : next,
                              );
                            },
                            onHorizontalDragCancel: () {
                              if (dragging) {
                                dragging = false;
                                go(position.round());
                              }
                            },
                            onTapUp: (e) => tap(e.localPosition),
                            onLongPressStart: (e) {
                              final target = front(e.localPosition);
                              if (target != null && identical(down, target)) {
                                focusBook(target);
                              }
                            },
                            child: RepaintBoundary(
                              child: ClipRect(
                                child: IgnorePointer(
                                  child: _scene(scene, cache),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
            infoBlock(b, tiny, phone),
            SizedBox(
              height: strip,
              child: Center(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 190),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween(
                        begin: !wide && child.key == const Key('singleActions')
                            ? Offset.zero
                            : const Offset(0, .10),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: menu
                      ? panelFor(focused!, tiny)
                      : bookNavigation(rows, tiny),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
