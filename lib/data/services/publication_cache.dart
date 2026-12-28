import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/io/publication_cache_path.dart';
import '../../engine/parsers/epub/publication_section_store.dart';

/// 各格式、两种排版共用的可重建正文与资源。当前章及近期所需文件先登记
/// 再回收，另一后台任务不能删掉仍在显示的图片。
class PublicationCache {
  PublicationCache(
    String cacheRoot,
    String bookId,
    String digest, {
    String? epoch,
    this.epubStyleTree = false,
  }) : root = p.join(cacheRoot, 'reading'),
       directory = p.join(
         cacheRoot,
         'reading',
         bookId,
         digest,
         _contentRevision,
       ),
       epoch = epoch ?? processEpoch;

  // content30：四边定位进入样式表；正文归属排除已裁掉的标签间空白。
  // 正文写入和对外图片路径必须共用版本，避免升级后图片写在新目录、读旧目录。
  // content31：MathML 显示结构和来源节点编号随章节缓存。
  // content32：CSS 背景资源的来源路径和条件样式依赖随章节保存。
  // content33：body 相对字号按完整继承链计算，作废此前缺少外层倍率的样式。
  // content34：hr 浏览器默认样式进入统一样式表。
  // content36：旧式 HTML 字号改为正文加固定差值，并保留按当前字号重算的来源。
  // content37：hr currentColor 特殊绘色；强制重建缺少标题声明资料的旧缓存。
  // content39：章首显示索引同步、代码源码断行及标签边界缩进、NBSP留白和脚注配对。
  // content41：中英文括号编号与明确回链身份；继承属性按统一注册表传递。
  // content43：旧式HTML颜色/对齐与圈码脚注；正文和块号保持不变。
  // content44：列表内段落编号、旧式p对齐与空白段断点重新核对。
  // content45：hidden 空章题不再产生边距，旧章节原地补齐显示来源。
  // content46：保留解析后的字体族候选和章内 @font-face 资料。
  // content47：保存图片脚注的目标地址。
  // content48：保存书内全角空格的显示宽度，正文字符与位置不变。
  // content49：卷首页保留背景的固定定位声明，供简化排版完整绘制。
  // content50：更新 EPUB 的 CSS 背景、字体路径以及 img 的 HTML 尺寸提示。
  // content51：按归档路径展开带空格或 URL 编码的 CSS 导入。
  // content52：重算旧 SVG 的自然尺寸，并保留只有比例的图片标记。
  // content53：空 colgroup 的 span 与不换行空格的原文位置随章节保存。
  // content54：按行组保存跨行范围，载入表格纵向样式。
  // content55：表格方向和表题样式进入按需读取缓存。
  // content56：保留 html 根元素的纸面样式，旧书按需重新读取当前章。
  // content57：重新区分 thead 默认避断与作者显式重置为 auto 的旧章节。
  // 旧章节未保存作者指定的跨页盒子装饰方式，需要从原书重新解析。
  // content59：重新解析颜色透明度、椭圆圆角和视口相关尺寸。
  // content60：从旧 HTML 图片属性重新生成浮动方向及四边留白。
  // content61：重新读取章首出血声明和全书重复的章首插画模板。
  // content62：已有书从原书补读独立封面资料。
  // content63：已有书重新取得图片后旧式 HTML 图注的对齐提示。
  // 重新读章时恢复旧表格列宽，并让段末的连续换行留在原段落。
  // 旧章节缺少多看图片 alt 的脚注身份，读到时从 EPUB 重新生成。
  // content68：重新取得原书超链接的颜色规则，区分它与正文的继承色。
  // content69：恢复 EPUB 图片占位，重新生成缺少外链图片的章节。
  // content70：重新解析被 XHTML 自闭合脚本、样式或标题截断的章节。
  // content71：重新读取旧章中的脚注错链和占位回链，不改变原文坐标。
  static const _contentRevision = 'content71';
  static String get contentRevision => _contentRevision;
  static final processEpoch = DateTime.now().microsecondsSinceEpoch.toString();
  static const budget = 64 * 1024 * 1024;
  static const checkInterval = 8 * 1024 * 1024;
  final String root, directory, epoch;
  final bool epubStyleTree;
  // 图片与旧版共用。章节读取、写入和正在阅读的文件保护都使用同一子目录。
  String get _chapterFolder =>
      epubStyleTree ? p.join('chapters', 'css1') : 'chapters';
  String get chapterDirectory => p.join(directory, _chapterFolder);

  /// 相同书、摘要及转换版本在另一缓存根下的正文路径，只做路径换算。
  String chapterDirectoryIn(String cacheRoot) =>
      p.join(cacheRoot, 'reading', p.relative(chapterDirectory, from: root));
  File chapterFile(String name) => file(p.join(_chapterFolder, name));
  final _id =
      '$pid-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';
  final _chapters = <String, Set<String>>{};
  final _readingChapters = <String, Set<String>>{};
  final _preparing = <String>{};
  int _added = 0;
  bool _checked = false;
  bool _closed = false;
  int _preparationDepth = 0;
  Future<void>? _registration;
  Set<String> _savedPaths = {};
  bool _leaseAvailable = true;
  String get _lease => p.join(root, '.pins', '$epoch-$_id.json');
  File get _trimGuard => File(p.join(root, '.pins', '$epoch-trimming.lock'));

  static String effectiveRoot(String libraryRoot, String? cacheRoot) =>
      cacheRoot ?? p.join(p.dirname(libraryRoot), 'cache');
  static String assets(String cacheRoot, String bookId, String digest) =>
      p.join(cacheRoot, 'reading', bookId, digest, _contentRevision, 'assets');

  /// 简化排版的 SVG 可以包含书内位图，使用独立路径；原书会话仍读取原件。
  static String readerAsset(String entry) => p.join(
    entry.toLowerCase().endsWith('.svg') ? 'svg-images-v1' : 'assets',
    publicationCachePath(entry),
  );

  File file(String relative) {
    final path = p.normalize(p.join(directory, relative));
    if (!p.isWithin(directory, path)) throw const FormatException('阅读缓存路径越界');
    return File(path);
  }

  void preparing(File file) {
    _preparing.add(file.path);
    _saveLease();
  }

  /// 一个章节或一批并发资源准备期间，先保护本书目录；不用为每张图片
  /// 重写一次保护记录。任务结束才发布实际所需文件，再执行容量回收。
  Future<void> beginPreparation() {
    _preparationDepth++;
    return _preparationDepth == 1
        ? _registration = _registerPreparation()
        : _registration!;
  }

  Future<void> _registerPreparation() async {
    final guard = _trimGuard;
    var acquired = false;
    try {
      guard.parent.createSync(recursive: true);
      while (!acquired) {
        try {
          // exclusive创建对同进程的不同isolate同样互斥；Dart在Linux上的
          // FileLock只属于进程，不能用来隔开这些后台任务。
          guard.createSync(exclusive: true);
          acquired = true;
        } on FileSystemException {
          if (!guard.existsSync()) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      }
      // 清理结束后先登记整书保护，再检查／读取缓存，避免命中后被删除。
      _saveLease();
    } on FileSystemException {
      _leaseAvailable = false;
    } finally {
      if (acquired) guard.deleteSync();
    }
  }

  void endPreparation() {
    assert(_preparationDepth > 0);
    _preparationDepth--;
    if (_preparationDepth == 0) {
      _saveLease();
      trim();
    }
  }

  void pin(String chapter, Iterable<File> files) {
    _chapters.remove(chapter);
    _chapters[chapter] = files.map((file) => file.path).toSet();
    _trimChapters();
    _preparing.clear();
    _saveLease();
  }

  bool get hasReadingChapters => _readingChapters.isNotEmpty;

  /// 阅读器和动画各自持有窗口，近期章节的LRU不能挤掉仍在使用的图片。
  void retainReadingChapters(String owner, Iterable<String> chapters) {
    final ids = chapters.toSet();
    if (ids.isEmpty) {
      _readingChapters.remove(owner);
    } else {
      _readingChapters[owner] = ids;
    }
    _trimChapters();
    _saveLease();
  }

  void _trimChapters() {
    final held = _readingChapters.values.expand((ids) => ids).toSet();
    // 长章读过的段落可以很多，只保留近期图片供相邻页和滚动窗口使用。
    final recent = <String, int>{};
    for (final key in _chapters.keys.toList().reversed) {
      final separator = key.indexOf('@');
      if (separator < 0) continue;
      final chapter = key.substring(0, separator);
      if (recent.update(chapter, (n) => n + 1, ifAbsent: () => 1) > 8) {
        _chapters.remove(key);
      }
    }
    while (_chapters.length > 4) {
      final idle = _chapters.keys
          .where((id) => !held.contains(id.split('@').first))
          .firstOrNull;
      if (idle == null) break;
      _chapters.remove(idle);
    }
  }

  void _saveLease() {
    final file = File(_lease);
    final paths = _preparationDepth > 0
        ? {directory}
        : {..._preparing, ..._chapters.values.expand((paths) => paths)};
    if (paths.any((path) => !p.isWithin(root, path))) {
      throw const FormatException('阅读缓存保护路径越界');
    }
    if (_leaseAvailable &&
        paths.length == _savedPaths.length &&
        paths.containsAll(_savedPaths)) {
      return;
    }
    try {
      file.parent.createSync(recursive: true);
      final temporary = File('${file.path}.next');
      temporary.writeAsStringSync(jsonEncode(paths.toList()), flush: false);
      temporary.renameSync(file.path);
      _savedPaths = paths;
      _leaseAvailable = true;
    } on FileSystemException {
      // 磁盘不足等缓存故障不能阻止TXT／纯文字章节直接读取原书。
      // 保护记录未发布时，本会话不清理其他文件；后续写入可重新尝试。
      _leaseAvailable = false;
    }
  }

  /// 在线分块和长章分节由各自的写入器发布，也要计入同一目录的容量。
  /// 覆盖旧文件时允许暂时多算，真正淘汰前会核实实际大小。
  void recordWrite(int bytes) => _added += bytes;

  /// 缩略图写入期间由整书任务保护，写好即可参与回收。正文资源通常需保留到章节登记。
  /// 使用独立临时文件，多个后台任务可以同时生成同一份不可变资源。
  void write(File target, List<int> bytes, {bool retainUntilPinned = true}) {
    assert(retainUntilPinned || _preparationDepth > 0);
    if (retainUntilPinned) preparing(target);
    target.parent.createSync(recursive: true);
    final next = File('${target.path}.$epoch.$_id.pending');
    try {
      next.writeAsBytesSync(bytes, flush: false);
      try {
        next.renameSync(target.path);
        recordWrite(bytes.length);
      } on FileSystemException {
        if (!target.existsSync()) rethrow;
        next.deleteSync();
      }
    } finally {
      if (next.existsSync()) next.deleteSync();
    }
  }

  /// 正文任务已交接后只清章节JSON；正在显示的原书资源另由书籍会话保护。
  static void clearChapters(String cacheRoot, [String? bookId]) {
    final root = Directory(p.join(cacheRoot, 'reading'));
    if (!root.existsSync()) return;
    final books = bookId == null
        ? root.listSync(followLinks: false).whereType<Directory>()
        : [Directory(p.join(root.path, bookId))];
    for (final book in books) {
      if (!book.existsSync() || p.basename(book.path) == '.pins') continue;
      for (final source
          in book.listSync(followLinks: false).whereType<Directory>()) {
        // 升级后旧版正文目录（content13 等）可能还在，一并清掉；保留 assets。
        for (final entry
            in source.listSync(followLinks: false).whereType<Directory>()) {
          if (!p.basename(entry.path).startsWith('content')) continue;
          for (final name in [
            'chapters',
            ...PublicationSectionStore.derivedFolders,
          ]) {
            final chapters = Directory(p.join(entry.path, name));
            if (chapters.existsSync()) chapters.deleteSync(recursive: true);
          }
        }
      }
    }
  }

  /// 普通检查合并新增字节。force 用于明确要求跳过统计值、按实际文件复核。
  void trim({bool force = false}) {
    if (_preparationDepth > 0 || !_leaseAvailable) return;
    if (!force && !_closed && _checked && _added < checkInterval) return;
    final directory = Directory(root);
    if (!directory.existsSync()) return;
    final guard = _trimGuard;
    final pins = guard.parent;
    final usage = File(p.join(pins.path, '$epoch-bytes'));
    final recount = File(p.join(pins.path, '$epoch-recount'));
    var locked = false;
    try {
      pins.createSync(recursive: true);
      // 清理不排队；只在能立即取得发布保护记录的互斥文件时执行。
      // 文件名含进程epoch，进程异常退出也不会阻塞下一次启动。
      guard.createSync(exclusive: true);
      locked = true;
      // 静态变量无法跨 isolate 共用。沿用保护记录的互斥文件，每个缓存根和
      // 进程只做一次初始盘点。换书、关书和网盘落盘通常只需合并新增字节。
      if (recount.existsSync()) {
        recount.deleteSync();
        force = true;
      }
      if (usage.existsSync()) {
        if (!force) {
          final previous = int.tryParse(usage.readAsStringSync());
          if (previous != null &&
              previous >= 0 &&
              previous + _added <= budget) {
            if (_added > 0) usage.writeAsStringSync('${previous + _added}');
            _checked = true;
            _added = 0;
            return;
          }
        }
        // 盘点中断时，下一次不能沿用旧的统计值。
        usage.deleteSync();
      }
      final total = _measureAndTrim(directory, pins);
      if (total == null) return;
      // 仍在显示的资源可能暂时超限。保留真实大小，关闭释放保护后重试。
      usage.writeAsStringSync('$total');
      _checked = true;
      _added = 0;
    } on FileSystemException {
      // 另一后台任务正在持锁时不阻塞正文。当前写入者可能马上关闭，
      // 留下标记让下一位接手的任务重新核实，不能直接丢弃这批增量。
      if (_added > 0) {
        try {
          recount.createSync();
        } on FileSystemException {
          // 磁盘故障不影响已准备好的正文。
        }
      }
    } finally {
      if (locked) guard.deleteSync();
    }
  }

  /// 首次盘点或估算超限后才进入这里。按真实大小决定是否淘汰，
  /// 避免覆盖、用户手动清理等造成的高估提前删除可复用文件。
  int? _measureAndTrim(Directory directory, Directory pins) {
    final protected = <String>{};
    if (pins.existsSync()) {
      for (final file in pins.listSync(followLinks: false).whereType<File>()) {
        if (!p.basename(file.path).startsWith('$epoch-')) {
          // All writable workers receive the main process epoch. Read-only
          // listening workers never create leases. Prior-process leases can
          // therefore be reclaimed without expiring an active reader.
          try {
            file.deleteSync();
          } on FileSystemException {
            /* Closing. */
          }
          continue;
        }
        if (!file.path.endsWith('.json')) {
          continue;
        }
        try {
          for (final path in jsonDecode(file.readAsStringSync()) as List) {
            if (path is String && p.isWithin(root, path)) protected.add(path);
          }
        } on FileSystemException {
          // Another worker has closed; its lease no longer protects a file.
        } on FormatException {
          // Failed atomic lease read: leave cache intact for this round.
          return null;
        }
      }
    }
    final files = <(File, int, DateTime)>[];
    var total = 0;
    for (final file
        in directory
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      if (p.isWithin(pins.path, file.path) ||
          p.basename(file.path) == '.trim-lock' ||
          file.path.endsWith('.pending')) {
        continue;
      }
      try {
        final stat = file.statSync();
        if (stat.type != FileSystemEntityType.file) continue;
        total += stat.size;
        files.add((file, stat.size, stat.modified));
      } on FileSystemException {
        /* A parallel trim already removed it. */
      }
    }
    if (total <= budget) {
      return total;
    }
    files.sort((a, b) => a.$3.compareTo(b.$3));
    // 小文件占满预算时，若只腾出本次写入量，每换一本书又要遍历所有文件。
    // 真正超限后最多多腾出一个检查周期。不能为留空而删掉一整张大图。
    const target = budget - checkInterval;
    for (final entry in files) {
      if (total <= target) break;
      if (protected.any(
        (path) => path == entry.$1.path || p.isWithin(path, entry.$1.path),
      )) {
        continue;
      }
      if (total <= budget && total - entry.$2 < target) break;
      try {
        entry.$1.deleteSync();
        total -= entry.$2;
      } on FileSystemException {
        /* In use or already reclaimed. */
      }
    }
    return total;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final file = File(_lease);
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // 缓存关闭不影响源书交接；下次进程启动会回收旧保护记录。
    }
    if (_checked || _added > 0 || _chapters.isNotEmpty) trim();
  }
}
