import 'package:flutter/material.dart';

import '../../../../../domain/models/import_job.dart';
import '../../../../core/theme/gt_tokens.dart';
import '../../../import/view_models/import_view_model.dart';
import '../../../import/widgets/shelf_import_tile.dart';

/// 只为当前导入的书保留一行。队列仍由导入页管理，动画不阻塞下一本。
class SpineImportStrip extends StatefulWidget {
  const SpineImportStrip({
    super.key,
    required this.items,
    this.batchActive = false,
  });

  final Map<String, ImportItem> items;
  final bool batchActive;

  @override
  State<SpineImportStrip> createState() => _SpineImportStripState();
}

class _SpineImportStripState extends State<SpineImportStrip>
    with SingleTickerProviderStateMixin {
  ImportItem? _current, _outgoing;
  late final _slide = AnimationController(vsync: this, value: 1)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        setState(() {
          _outgoing = null;
          _sync();
        });
      }
    });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(SpineImportStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final items = widget.items;
    final running = items.values.where((item) => item.isRunning).firstOrNull;
    final previous = _current;
    final latest = previous == null ? null : items['import:${previous.key}'];
    final waiting =
        widget.batchActive ||
        items.values.any((item) => item.stage == ImportStage.waiting);
    // 两次进度通知之间可能只有等待项，沿用上一张完成卡片，不让书架上下跳。
    final next =
        running ??
        (waiting
            ? (latest?.stage == ImportStage.done ? latest : previous)
            : items.values
                  .where((item) => item.stage == ImportStage.failed)
                  .firstOrNull);
    if (MediaQuery.disableAnimationsOf(context)) {
      _slide.stop();
      _outgoing = null;
      _current = next;
      return;
    }
    if (next?.key == previous?.key) {
      _current = next;
      return;
    }
    // 很小的 TXT 可能一帧内连续完成。当前过渡结束后直接取最新任务，
    // 不给每条历史进度排动画，也不同时绘制超过两张卡片。
    if (_slide.isAnimating) return;
    _outgoing = latest?.stage == ImportStage.done ? latest : previous;
    _current = next;
    if (_outgoing == null) return;
    _slide.duration = Duration(milliseconds: next == null ? 220 : 360);
    _slide.forward(from: 0);
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  Widget _card(ImportItem item, {required bool leaving}) {
    final key = 'import:${item.key}';
    final end = _current == null ? 1.0 : 220 / 360;
    final curve = leaving
        ? Interval(0, end, curve: Curves.easeIn)
        : const Interval(100 / 360, 1, curve: Curves.easeOut);
    // 位移可以同时进行，文字和进度环要错开显现，避免两行字重叠。
    final fade = leaving
        ? Interval(0, end, curve: Curves.easeOut)
        : const Interval(190 / 360, 1, curve: Curves.easeOut);
    return AnimatedBuilder(
      key: ValueKey(key),
      animation: _slide,
      child: ShelfImportTile(
        book: importPlaceholder(key, item),
        item: item,
        listMode: true,
        titleMaxLines: 3,
      ),
      builder: (context, child) {
        final time = _slide.isAnimating ? _slide.value : 1.0;
        final t = curve.transform(time);
        final alpha = fade.transform(time);
        return IgnorePointer(
          ignoring: leaving || t < .5,
          child: Transform.translate(
            offset: Offset(36 * (leaving ? -t : 1 - t), 0),
            child: Opacity(opacity: leaving ? 1 - alpha : alpha, child: child),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = _current == null && _outgoing == null
        ? const SizedBox(width: double.infinity)
        : ClipRect(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: SizedBox(
                height: GtSize.listBookWidth / GtSize.shelfBookRatio,
                child: Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: [
                    if (_outgoing case final item?) _card(item, leaving: true),
                    if (_current case final item?) _card(item, leaving: false),
                  ],
                ),
              ),
            ),
          );
    if (MediaQuery.disableAnimationsOf(context)) return content;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      child: content,
    );
  }
}
