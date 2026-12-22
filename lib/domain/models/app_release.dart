const releaseHome = 'https://github.com/lolipop54/TaleTin/releases';

/// 构建号与 Android 分架构偏移都不是发布版本的一部分。
class ReleaseVersion implements Comparable<ReleaseVersion> {
  ReleaseVersion._(this.parts);
  final List<int> parts;
  String get base => parts.take(3).join('.');
  @override
  String toString() => parts.join('.');

  static ReleaseVersion? parse(String tag, [String? title]) {
    final match = RegExp(r'^[vV]?(\d{1,9}\.\d{1,9}\.\d{1,9}(?:\.\d{1,9})?)$')
        .firstMatch(tag.trim());
    if (match == null) return null;
    final value = ReleaseVersion._(
      match[1]!.split('.').map(int.parse).toList(),
    );
    // 旧版标签 v1.2.9，标题却是 Release v1.2.9.1。仅接受明确且同源的修订号。
    if (value.parts.length == 3 && title != null) {
      final extra = parse(
        title.trim().replaceFirst(
          RegExp(r'^release\s+', caseSensitive: false),
          '',
        ),
      );
      if (extra?.base == value.base && extra!.parts.length == 4) return extra;
    }
    return value;
  }

  static ReleaseVersion installed(String version, String release) {
    final local = parse(version)!;
    final specified = parse(release);
    if (local.parts.length == 3 && specified?.base == local.base) {
      return specified!;
    }
    return local;
  }

  @override
  int compareTo(ReleaseVersion other) {
    for (var i = 0; i < 4; i++) {
      final diff = (i < parts.length ? parts[i] : 0).compareTo(
        i < other.parts.length ? other.parts[i] : 0,
      );
      if (diff != 0) return diff;
    }
    return 0;
  }
}

class ReleaseAsset {
  ReleaseAsset(this.name, this.size, this.url, this.digest);
  final String name;
  final int size;
  final Uri url;
  final String? digest;

  static ReleaseAsset? read(Map<String, dynamic> json, String tag) {
    final name = json['name'] as String;
    final url = Uri.parse(json['browser_download_url'] as String);
    final size = json['size'] as int;
    // 不拼接下载地址，也不允许从发布说明或其他仓库取得安装包和校验清单。
    if (json['state'] != 'uploaded' ||
        size <= 0 ||
        !RegExp(r'^[a-zA-Z0-9_+.-]+$').hasMatch(name) ||
        url.scheme != 'https' ||
        url.host != 'github.com' ||
        url.port != 443 ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.pathSegments.length != 6 ||
        url.pathSegments.take(4).join('/').toLowerCase() !=
            'lolipop54/taletin/releases/download' ||
        url.pathSegments[4] != tag ||
        url.pathSegments.last != name) {
      return null;
    }
    final hash = (json['digest'] as String?)?.toLowerCase();
    if (hash != null && !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(hash)) {
      return null;
    }
    return ReleaseAsset(name, size, url, hash?.substring(7));
  }

  Map<String, Object?> toJson() => {
    'state': 'uploaded',
    'name': name,
    'size': size,
    'browser_download_url': url.toString(),
    if (digest != null) 'digest': 'sha256:$digest',
  };
}

class AppRelease {
  AppRelease({
    required this.id,
    required this.tag,
    required this.title,
    required this.published,
    required this.body,
    this.assets = const [],
  }) : number = ReleaseVersion.parse(tag, title);
  final int id;
  final String tag, title, body;
  final DateTime published;
  final ReleaseVersion? number;
  final List<ReleaseAsset> assets;
  String get version => number == null ? tag : 'v$number';
  String get date => published.toLocal().toIso8601String().substring(0, 10);
  Uri get page => Uri.parse('$releaseHome/tag/${Uri.encodeComponent(tag)}');
  ReleaseAsset? get checksums =>
      assets.where((a) => a.name == 'SHA256SUMS.txt').singleOrNull;

  factory AppRelease.fromJson(Map<String, dynamic> json) {
    final tag = json['tag_name'] as String;
    if (tag.isEmpty) throw const FormatException('缺少版本标签');
    return AppRelease(
      id: json['id'] as int,
      tag: tag,
      title: json['name'] as String? ?? '',
      published: DateTime.parse(json['published_at'] as String),
      body: json['body'] as String? ?? '',
      assets: [
        for (final entry in json['assets'] as List? ?? const [])
          ?ReleaseAsset.read(entry, tag),
      ],
    );
  }

  Map<String, Object> toJson() => {
    'id': id,
    'tag_name': tag,
    'name': title,
    'published_at': published.toUtc().toIso8601String(),
    'body': body,
    if (assets.isNotEmpty) 'assets': assets,
  };
}

typedef AvailableUpdate = ({AppRelease release, List<ReleaseAsset> packages});

class UpdateTarget {
  const UpdateTarget.windows() : windows = true, abi = null, basic = null;
  const UpdateTarget.android(this.abi, this.basic) : windows = false;
  final bool windows;
  final String? abi;
  final bool? basic;

  AvailableUpdate? find(
    ReleaseVersion installed,
    Iterable<AppRelease> releases,
  ) {
    AvailableUpdate? best;
    for (final release in releases) {
      if (release.id < 0) continue;
      final version = release.number;
      if (version == null ||
          version.compareTo(installed) <= 0 ||
          // 历史 1.2.9.1 和 1.2.9.2 的已装版本字段完全相同。新发版均写明修订号。
          (installed.parts.length == 3 &&
              installed.base == '1.2.9' &&
              version.base == installed.base) ||
          (best != null && version.compareTo(best.release.number!) <= 0)) {
        continue;
      }
      final packages = _match(release, version);
      if (packages.isNotEmpty) best = (release: release, packages: packages);
    }
    return best;
  }

  List<ReleaseAsset> _match(AppRelease release, ReleaseVersion version) {
    final prefix =
        r'^TaleTin-v?' +
        RegExp.escape(version.base) +
        (version.parts.length == 4 ? '(?:\\.${version.parts.last})?' : '') +
        r'(?:\+\d+)?-';
    ReleaseAsset? one(String suffix) {
      final pattern = RegExp(
        '$prefix$suffix'
        r'$',
        caseSensitive: false,
      );
      final match = release.assets
          .where((a) => pattern.hasMatch(a.name))
          .singleOrNull;
      if (match?.digest == null && release.checksums == null) return null;
      return match;
    }

    if (windows) {
      return [
        ?one(r'windows-x64-Setup(?:-unsigned)?\.exe'),
        ?one(r'windows-x64-Portable(?:-unsigned)?\.zip'),
      ];
    }
    if (abi == null || basic == null) return [];
    final edition = basic! ? 'basic-' : '(?:full-)?';
    final apk = one(
      '$edition${RegExp.escape(abi!)}'
      r'(?:-release)?\.apk',
    );
    return [?apk];
  }
}
