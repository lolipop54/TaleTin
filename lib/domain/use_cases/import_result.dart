part of 'import_books.dart';

/// 单本文件的导入结果。
class ImportResult {
  const ImportResult({
    required this.key,
    required this.stage,
    this.bookId,
    this.failure,
    this.note,
  });

  /// 与 [ImportProgress.key] 对应，界面用它更新队列条目
  final String key;
  final ImportStage stage;

  /// 提交后可见的书籍 ID（done / duplicate 有值）
  final String? bookId;
  final ImportFailure? failure;

  /// 非致命提示（如「文件容器不完全符合 EPUB 规范」）
  final String? note;
}
