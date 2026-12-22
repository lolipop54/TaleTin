part of 'import_books.dart';

extension _ImportFormat on ImportBooksUseCase {
  /// ZIP 家族共用文件头。先判断候选格式，再核对目录，避免误把漫画保存成 EPUB。
  Future<(Uint8List, BookFormat)> _probeFile(
    String path,
    String name,
    int length,
  ) async {
    final header = await _readHeader(path);
    final candidate = _parsers.probe(
      FileProbe(header: header, sizeBytes: length, fileName: name),
    );
    if (candidate == null) {
      throw const ImportFailure(ImportErrorCode.unsupportedFormat);
    }
    final registry = _parsers;
    if (candidate.isImageArchive && registry is ZipFormatResolver) {
      return (
        header,
        await (registry as ZipFormatResolver).resolveZip(path, candidate),
      );
    }
    return (header, candidate);
  }

  /// 读取文件头，用于格式探测与编码识别。
  Future<Uint8List> _readHeader(String path) async {
    final file = File(path);
    final length = await file.length();
    final size = length < ImportBooksUseCase.headerBytes
        ? length
        : ImportBooksUseCase.headerBytes;
    final handle = await file.open();
    try {
      return await handle.read(size);
    } finally {
      await handle.close();
    }
  }
}
