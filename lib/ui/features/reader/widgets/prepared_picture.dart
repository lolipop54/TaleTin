part of 'prepared_page.dart';

/// 按当前屏幕准备图片书的单页材料，与文字页共享图像缓存和释放时机。
Future<PreparedPage> loadPreparedPicture(
  PageCanvas page,
  Size pixels,
  ImageConfiguration configuration, {
  required bool cover,
}) async {
  final path = page.layout.content.blocks.single.resourcePath!;
  final resolved = page.resolveResource(path);
  final provider = PictureRaster(resolved, pixels, cover: cover);
  final image = page.layout.content.displaySourceJson?['damaged'] == true
      ? null
      : await PreparedPage._loadImage(provider, configuration);
  return PreparedPage._(page, {path: image}, previewKey: (path, resolved));
}
