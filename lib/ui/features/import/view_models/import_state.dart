part of 'import_view_model.dart';

typedef ImportBatchProgress = ({
  Object id,
  int current,
  int total,
  bool folder,
  bool stopping,
});

/// 每次选择单独计数、取消。文件夹分段登记时只保留当前段的路径。
class _ImportBatch {
  _ImportBatch(this.total, {this.folder = false});

  final int total;
  final bool folder;
  final id = Object();
  final keys = <String>{};
  final cancel = CancelToken();
  Future<void>? cleanup;
  int current = 1;
  bool stopping = false;

  ImportBatchProgress get progress => (
    id: id,
    current: current,
    total: total,
    folder: folder,
    stopping: stopping,
  );
}

/// 导入队列中的一条文件记录。
class ImportItem {
  const ImportItem({
    required this.document,
    this.format,
    this.stage = ImportStage.waiting,
    this.copiedBytes = 0,
    this.parseFraction,
    this.bookId,
    this.failure,
    this.note,
    this.charset,
    this.charsetConfident = false,
    this.sample,
    this.txtChoice,
    this.coverBytes,
  });

  final PickedDocument document;

  /// 文件头探测出的真实格式；null 表示暂未探测或不支持
  final BookFormat? format;
  final ImportStage stage;

  /// 已复制字节（复制阶段）
  final int copiedBytes;

  /// 解析进度 0–1；null 表示不定进度
  final double? parseFraction;
  final String? bookId;
  final Uint8List? coverBytes;

  final ImportFailure? failure;
  final String? note;

  /// TXT 识别出的编码与置信度
  final String? charset;
  final bool charsetConfident;

  /// 供编码预览使用的文件头样本
  final Uint8List? sample;

  /// 用户在预览面板里确认过的编码与章节规则
  final TxtImportChoice? txtChoice;

  String get key => document.uri;

  bool get isRunning =>
      stage == ImportStage.copying ||
      stage == ImportStage.parsing ||
      stage == ImportStage.committing;

  bool get isTxt => format == BookFormat.txt;

  /// 「已选 3 本 · 128 MB」中的体积部分
  String get sizeLabel => _formatBytes(document.sizeBytes);

  /// 复制进度 0–1；大小未知时为 null
  double? get copyFraction {
    final total = document.sizeBytes;
    if (total == null || total <= 0) return null;
    return (copiedBytes / total).clamp(0.0, 1.0);
  }

  ImportItem copyWith({
    BookFormat? format,
    ImportStage? stage,
    int? copiedBytes,
    double? parseFraction,
    String? bookId,
    ImportFailure? failure,
    bool clearFailure = false,
    String? note,
    bool clearNote = false,
    String? charset,
    bool? charsetConfident,
    Uint8List? sample,
    TxtImportChoice? txtChoice,
    Uint8List? coverBytes,
  }) {
    return ImportItem(
      document: document,
      format: format ?? this.format,
      stage: stage ?? this.stage,
      copiedBytes: copiedBytes ?? this.copiedBytes,
      parseFraction: parseFraction ?? this.parseFraction,
      bookId: bookId ?? this.bookId,
      failure: clearFailure ? null : (failure ?? this.failure),
      note: clearNote ? null : (note ?? this.note),
      charset: charset ?? this.charset,
      charsetConfident: charsetConfident ?? this.charsetConfident,
      sample: sample ?? this.sample,
      txtChoice: txtChoice ?? this.txtChoice,
      coverBytes: coverBytes ?? this.coverBytes,
    );
  }
}

/// 导入页状态。
class ImportState {
  const ImportState({
    this.items = const [],
    this.batches = const [],
    this.picking = false,
    this.running = false,
  });

  final List<ImportItem> items;
  // 仅包含尚未结束的选择。实际开始解析的批次排在最前面。
  final List<ImportBatchProgress> batches;
  ImportBatchProgress? get batchProgress => batches.firstOrNull;
  ImportBatchProgress? get folderProgress =>
      batches.where((batch) => batch.folder).firstOrNull;

  /// 正在等待系统选择器返回
  final bool picking;

  /// 队列里还有任务在跑
  final bool running;

  int get totalBytes =>
      items.fold(0, (sum, item) => sum + (item.document.sizeBytes ?? 0));

  String get summary => '已选 ${items.length} 本 · ${_formatBytes(totalBytes)}';

  ImportState copyWith({
    List<ImportItem>? items,
    List<ImportBatchProgress>? batches,
    bool? picking,
    bool? running,
  }) {
    return ImportState(
      items: items ?? this.items,
      batches: batches ?? this.batches,
      picking: picking ?? this.picking,
      running: running ?? this.running,
    );
  }

  /// 需要用户在导入前确认编码的 TXT（自动识别结果不确定）
  List<ImportItem> get pendingTxtConfirmation =>
      items.where((i) => i.isTxt && !i.charsetConfident).toList();
}
