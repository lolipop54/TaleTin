part of 'chapter_layout.dart';

/// 排版任务令牌：参数变化或切章后旧任务作废，结果不再上屏
/// （设计文档 4.1 第 6 条：丢弃过期排版结果）。
class LayoutToken {
  LayoutToken(this.version);

  final int version;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// 排版被取消（参数已变或已切章），调用方直接丢弃即可。
enum LayoutCancellationReason {
  requestCancelled,
  requestSuperseded,
  cacheEvicted,
  layoutInvalidated,
  taskDisposed,
}

class LayoutCancelled implements Exception {
  const LayoutCancelled([
    this.reason = LayoutCancellationReason.requestCancelled,
  ]);

  final LayoutCancellationReason reason;

  @override
  String toString() => 'LayoutCancelled';
}
