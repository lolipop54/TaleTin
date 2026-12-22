/// 预设编号持久保存，调整展示顺序时不能改变已有编号。
enum BookCoverPreset {
  parchment('parchment', '牛皮纸'),
  martial('martial', '武功秘籍'),
  mountains('mountains', '远山'),
  stars('stars', '星河'),
  botanical('botanical', '青叶'),
  ocean('ocean', '潮汐'),
  geometry('geometry', '构成'),
  cloth('cloth', '布纹');

  const BookCoverPreset(this.code, this.label);
  final String code, label;
}

/// null 表示跟随格式默认值；空选择明确使用原书封面，不覆盖原图。
class BookCoverChoice {
  const BookCoverChoice({
    this.preset,
    this.imagePath,
    this.hideText = false,
    this.followFormat = false,
  });
  static const galleryDirectory = 'cover-gallery';
  final BookCoverPreset? preset;
  final String? imagePath;
  final bool hideText;

  /// 单书只切换文字时仍跟随格式换背景，区别于点选「默认封面」。
  final bool followFormat;

  BookCoverChoice withHiddenText(bool hidden) => BookCoverChoice(
    preset: preset,
    imagePath: imagePath,
    hideText: hidden,
    followFormat: followFormat,
  );

  static BookCoverChoice? resolve(
    BookCoverChoice? book,
    BookCoverChoice? format,
  ) {
    if (book == null) return format;
    if (!book.followFormat) return book;
    return (format ?? const BookCoverChoice()).withHiddenText(book.hideText);
  }

  /// 新图及旧版格式默认图从书库根目录读取，旧版单书图从该书目录读取。
  static bool isLibraryImage(String path) =>
      path.startsWith('$galleryDirectory/') ||
      path.startsWith('global-covers/');

  static String libraryImagePath(String path, String bookId) =>
      isLibraryImage(path) ? path : '$bookId/$path';

  Map<String, Object?> toJson() => {
    'preset': preset?.code,
    'imagePath': imagePath,
    if (hideText) 'hideText': true,
    if (followFormat) 'followFormat': true,
  };

  factory BookCoverChoice.fromJson(Map<String, dynamic> json) {
    final code = json['preset'];
    final path = json['imagePath'] as String?;
    // 备份是外部输入，只接受新图库及两种旧位置生成的相对文件名。
    if (path != null &&
        !RegExp(
          r'^(cover-gallery/|covers/|global-covers/(txt|epub|mobi|azw3|pdf|cbz|zip)/)[a-zA-Z0-9-]+\.png$',
        ).hasMatch(path)) {
      throw const FormatException('自定义封面路径无效');
    }
    return BookCoverChoice(
      preset: BookCoverPreset.values.where((p) => p.code == code).firstOrNull,
      imagePath: path,
      hideText: json['hideText'] == true,
      followFormat: json['followFormat'] == true,
    );
  }
}
