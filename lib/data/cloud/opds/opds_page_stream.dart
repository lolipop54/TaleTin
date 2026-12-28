import 'dart:typed_data';

import '../../../domain/models/opds_catalog.dart';
import '../../../engine/parsers/epub/image_sniff.dart';
import '../remote_file.dart';
import 'opds_client.dart';
import 'opds_urls.dart';

/// OPDS-PSE 的页号从 0 开始。文件名给现有漫画目录和原页定位使用，
/// 不含实际链接，不提前获取图片。跨页拆分继续按读者的单书设置执行。
class OpdsPageStream {
  OpdsPageStream(this.path, this.file);
  final String path;
  final OpdsFile file;
  late final String _template = templateText(file.url.toString());
  late final entries = List.generate(
    file.pages!,
    (i) => RemoteEntry('$path/${(i + 1).toString().padLeft(6, '0')}.jpg'),
    growable: false,
  );

  Uri page(RemoteEntry entry) {
    final number = int.tryParse(entry.name.split('.').first) ?? 0;
    if (number < 1 ||
        number > entries.length ||
        entries[number - 1].path != entry.path) {
      throw changedFile;
    }
    if (file.pageUrls case final pages?) return pages[number - 1];
    return Uri.parse(
      _template
          .replaceAll('{pageNumber}', '${number - 1}')
          .replaceAll('{maxWidth}', '8192'),
    );
  }

  Future<Uint8List> image(
    OpdsClient client,
    RemoteEntry entry,
    bool opening,
  ) async {
    final bytes = await client.picture(
      page(entry),
      limit: 50 * 1024 * 1024,
      opening: opening,
    );
    if (sniffBitmapSize(bytes) == null) throw const CloudError('书库未返回有效的漫画图片');
    return bytes;
  }
}
