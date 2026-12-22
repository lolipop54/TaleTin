import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/errors/import_error.dart';
import '../../../core/io/source_digest.dart';
import '../../../core/io/source_fingerprint.dart';
import '../../../domain/models/book_document.dart';
import '../../../domain/models/source_content_index.dart';
import '../../../domain/services/book_parser.dart';
import '../../normalization/source_position_matcher.dart';
import '../epub/image_sniff.dart';
import 'comic_info.dart';
import 'image_archive_entries.dart';
import 'image_archive_order.dart';
import 'image_archive_toc.dart';

String pictureId(String entry) =>
    'pic_${sha256.convert(utf8.encode(entry)).toString().substring(0, 32)}';
String pictureAsset(String id) => 'pictures/$id.img';

/// 路径的摘要决定位置标识。重打包或在前面插一页后，原图的书签仍指向同一文件。
ChapterContent pictureChapter(
  String id,
  List<Object> position, {
  required bool rtl,
}) => ChapterContent(
  chapterId: id,
  blocks: [
    ContentBlock(
      id: 'b0',
      kind: BlockKind.image,
      weight: 1,
      resourcePath: 'res/${pictureAsset(id)}',
      resourceWidth: position[1] as int,
      resourceHeight: position[2] as int,
    ),
  ],
  displaySourceJson: {
    'fixedImagePage': true,
    'imageArchive': true,
    'archiveRtl': rtl,
    'doublePage': position[3] == 1,
    if (position[3] == -1) 'damaged': true,
  },
);

/// 不展开全书像素。只在文件头中取得页幅，定位时无需先读取前面几百页。
ImageSize? pictureDimensions(ImageArchiveEntries zip, String path) {
  try {
    var bytes = zip.read(path, prefix: 1024);
    var size = sniffBitmapSize(bytes);
    if (size == null) return null;
    if (size.width == 1 &&
        size.height == 1 &&
        sniffBitmapMime(bytes) == 'image/jpeg') {
      bytes = zip.read(path, prefix: 256 * 1024);
      size = sniffBitmapSize(bytes);
    }
    if (size == null ||
        size.width <= 0 ||
        size.height <= 0 ||
        size.width > 1000000 ||
        size.height > 1000000 ||
        size.width * size.height > 320000000) {
      return null;
    }
    return size;
  } on FileSystemException {
    rethrow;
  } catch (_) {
    return null;
  }
}

class ImageArchiveParser {
  const ImageArchiveParser();
  Future<BookDocument> parse(
    ParseRequest request, {
    required ParseProgress onProgress,
    ParseCover? onCover,
  }) async {
    final archive = ImageArchiveEntries(request.sourcePath);
    try {
      if (!archive.isPictureCollection) {
        throw const ImportFailure(ImportErrorCode.emptyContent, '没有找到图片集');
      }
      final info = ComicInfo.read(archive);
      final entries = orderedPictures(archive.images);
      final named = entries.indexWhere(namedCover);
      int? selectedCover;
      final matches = SourcePositionMatcher(request.locationAnchors);
      final chapters = <Chapter>[];
      final locations = <String, List<Object>>{};
      final widths = <ImageSize?>[];
      for (var i = 0; i < entries.length; i++) {
        final path = entries[i], id = pictureId(path);
        final size = pictureDimensions(archive, path);
        widths.add(size);
        final position = locations[id] = [
          path,
          size?.width ?? 3,
          size?.height ?? 4,
          size == null
              ? -1
              : info.spreads.contains(i)
              ? 1
              : 0,
        ];
        if (!matches.isEmpty) {
          matches.add(id, pictureChapter(id, position, rtl: info.rtl).blocks);
        }
        if (i % 64 == 0) onProgress(.7 * (i + 1) / entries.length);
      }
      String? coverPath;
      ImageSize? coverSize;
      for (final i in {
        ?info.cover,
        if (named >= 0) named,
        for (var j = 0; j < entries.length; j++) j,
      }) {
        final size = widths[i];
        if (size == null) continue;
        final Uint8List bytes;
        try {
          bytes = archive.read(entries[i]);
        } on FileSystemException {
          rethrow;
        } catch (_) {
          locations[pictureId(entries[i])]![3] = -1;
          continue;
        }
        final mime = sniffBitmapMime(bytes);
        if (mime == null) continue;
        selectedCover = i;
        coverSize = size;
        coverPath = 'res/cover.${mime.split('/').last}';
        final target = File(p.join(request.workDir, coverPath));
        target.parent.createSync(recursive: true);
        target.writeAsBytesSync(bytes);
        onCover?.call(bytes);
        break;
      }
      if (coverPath == null || selectedCover == null) {
        throw const ImportFailure(ImportErrorCode.emptyContent, '没有可读取的图片');
      }
      // 指定封面损坏时，目录和双页配对也要使用实际取到的封面。普通首图不另加目录项。
      final cover = info.cover != null || named >= 0 ? selectedCover : null;
      for (final id in locations.keys) {
        final i = chapters.length;
        final path = entries[i];
        final parent = p.posix.dirname(path);
        chapters.add(
          Chapter(
            id: id,
            ordinal: i,
            title:
                info.bookmarks[i] ??
                (i == cover
                    ? '封面'
                    : parent == '.'
                    ? p.posix.basenameWithoutExtension(path)
                    : p.posix.basename(parent)),
            contentPath: 'content/${request.contentVersion}/$id.json',
            href: path,
            textLength: 1,
          ),
        );
      }
      onProgress(.8);
      final digest = await importFileDigest(request.sourcePath);
      final stat = File(request.sourcePath).statSync();
      onProgress(1);
      return BookDocument(
        title: info.title.isEmpty
            ? p.basenameWithoutExtension(request.displayName)
            : info.title,
        author: info.author,
        chapters: chapters,
        coverPath: coverPath,
        coverWidth: coverSize?.width,
        coverHeight: coverSize?.height,
        toc: pictureToc(chapters, info.bookmarks, cover),
        tocRevision: kTocRevision,
        sourceIndex: SourceContentIndex(
          format: request.format.code,
          sourceDigest: digest,
          sourceBytes: stat.size,
          sourceStamp: sourceFingerprint(stat),
          chapters: locations,
          archiveRtl: info.rtl,
          coverEntries: [entries[selectedCover]],
        ),
        locationMatches: matches.finish(),
      );
    } finally {
      archive.close();
    }
  }
}

/// 恢复前按原包检查页序、条目和稳定 ID，防止索引指向不存在或未声明的其他资源。
void validatePictureIndex(String path, SourceContentIndex index) {
  final zip = ImageArchiveEntries(path);
  try {
    final names = orderedPictures(zip.images);
    if (!zip.isPictureCollection ||
        names.length != index.chapters.length ||
        index.images.isNotEmpty) {
      throw const FormatException('图片集索引与原件不一致');
    }
    var i = 0;
    for (final e in index.chapters.entries) {
      final key = names[i++];
      if (e.key != pictureId(key) ||
          e.value.length != 4 ||
          e.value.first != key) {
        throw const FormatException('图片集页序无效');
      }
      final size = pictureDimensions(zip, key);
      if (e.value[1] != (size?.width ?? 3) ||
          e.value[2] != (size?.height ?? 4) ||
          !const {-1, 0, 1}.contains(e.value[3])) {
        throw const FormatException('图片集尺寸无效');
      }
    }
  } finally {
    zip.close();
  }
}
