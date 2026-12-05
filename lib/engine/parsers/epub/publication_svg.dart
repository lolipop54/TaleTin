import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'epub_archive.dart';
import 'image_sniff.dart';

/// flutter_svg 的 image 节点只绘制内嵌位图。保留 SVG 的坐标、变换和矢量
/// 图形，只替换能在这本书中找到的位图地址。普通矢量图沿用原始字节。
Uint8List preparePublicationSvg(
  String entry,
  Uint8List bytes,
  Uint8List? Function(String) readResource,
) {
  final text = utf8.decode(bytes, allowMalformed: true);
  if (!text.contains('image') || !text.contains('href')) return bytes;
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return bytes;
  }
  final embedded = <String, (String, int)?>{};
  // 重复引用小 SVG 之外的大图时，Base64 会按出现次数写入输出。
  // 内嵌位图总量遵守单个书内资源的大小预算，避免把小文件放大到数百 MiB。
  var remainingBytes = EpubArchive.maxEntryBytes;
  var changed = false;
  for (final element in document.findAllElements('image', namespace: '*')) {
    final xlink = element.getAttributeNode(
      'href',
      namespace: 'http://www.w3.org/1999/xlink',
    );
    final link = element.getAttributeNode('href') ?? xlink;
    final ref = link?.value.trim();
    if (ref == null ||
        ref.isEmpty ||
        ref.startsWith('#') ||
        ref.startsWith('data:') ||
        remainingBytes == 0) {
      continue;
    }
    final path = resolveEntryPath(entry, ref);
    if (path == null) continue;
    final uri = embedded.putIfAbsent(path, () {
      final bitmap = readResource(path);
      if (bitmap == null || bitmap.length > remainingBytes) return null;
      final mime = sniffBitmapMime(bitmap);
      if (mime == null) return null;
      return ('data:$mime;base64,${base64Encode(bitmap)}', bitmap.length);
    });
    if (uri != null && uri.$2 <= remainingBytes) {
      remainingBytes -= uri.$2;
      link!.value = uri.$1;
      // SVG 2 的 href 优先。绘图库按本地属性名读取，去掉可能覆盖它的旧地址。
      if (xlink != null && xlink != link) element.attributes.remove(xlink);
      changed = true;
    }
  }
  return changed ? utf8.encode(document.toXmlString()) : bytes;
}
