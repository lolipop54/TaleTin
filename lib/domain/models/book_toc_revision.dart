part of 'book_document.dart';

/// 目录及 EPUB 显示资料的生成规则标记，仅用于跳过已完成的旧书修复。
/// 它们不改变正文坐标，也不递增正文版本或应用版本。
const int kKindleTocTitleRevision = 6;
const int kKindleTocVolumeRevision = 7;
const int kKindleTocChildRevision = 8;
const int kTocRevision = kKindleTocChildRevision;
const int kKindleTocPositionsRevision = 9;
const int kKindleTocRecoveryRevision = 10;

/// 新导入时同时保留单条目录的位置。旧书不用重新生成，备份按写入时的规则核对。
const int kKindleSingleAnchorRevision = 11;

/// 第 10 版复查 KF7 书内分卷；原有目录和位置仍能按写入时的规则核验。
bool needsTocRecovery(Map<String, dynamic> manifest, {String? legacyFormat}) {
  final revision = (manifest['tocRevision'] as num?)?.toInt() ?? 0;
  if (revision < 4) return true;
  final source = manifest['sourceIndex'];
  final format = source is Map ? source['format'] : legacyFormat;
  if (revision >= kTocRevision) {
    return revision < kKindleTocRecoveryRevision && isKindleTocFormat(format);
  }
  final chapters = manifest['chapters'];
  final first = chapters is List ? chapters.firstOrNull : null;
  final linked = first is Map && first['href'] != null;
  if (revision == 4) return linked;
  return format == null ? linked : isKindleTocFormat(format);
}

bool isKindleTocFormat(Object? format) => format == 'mobi' || format == 'azw3';
