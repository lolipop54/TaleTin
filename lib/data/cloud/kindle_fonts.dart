part of 'remote_kindle.dart';

/// 先保留字体在书内的记录号。只有排版实际选用该字族时才读取对应资源。
extension KindleFonts on RemoteKindle {
  static final _embed = RegExp(
    r'''url\(\s*["']?kindle:embed:([0-9a-v]+)(?:\?[^"')\s]*)?["']?\s*\)''',
    caseSensitive: false,
  );

  String _fontUrls(String css) => css.replaceAllMapped(_embed, (match) {
    final number = int.tryParse(match[1]!, radix: 32);
    if (number == null ||
        number <= 0 ||
        native.firstResourceRecord + number > _source.count) {
      return match[0]!;
    }
    return 'url(kfont-$number.ttf)';
  });

  Future<({Uint8List bytes, String digest})?> fontResource(
    String entry, {
    required void Function() onAbsent,
  }) async {
    final uid = int.tryParse(
      RegExp(r'^resource(\d+)\.(?:otf|ttf)$').firstMatch(entry)?[1] ?? '',
    );
    final number = uid == null
        ? int.tryParse(
            RegExp(r'^kfont-(\d+)\.ttf$').firstMatch(entry)?[1] ?? '',
          )
        : uid + 1;
    if (number == null ||
        number <= 0 ||
        native.firstResourceRecord + number > _source.count) {
      onAbsent();
      return null;
    }
    final record = native.firstResourceRecord + number - 1;
    final data = await _source.record(record);
    if (_closed) return null;
    if (data.length < 16 ||
        ByteData.sublistView(data).getUint32(0) != 0x464f4e54) {
      onAbsent();
      return null;
    }
    final bytes = native.decodeRemoteRecord(record, data, resource: true);
    final digest = await publicationFontDigest(bytes);
    return (bytes: bytes, digest: digest);
  }
}
