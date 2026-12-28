part of 'online_book.dart';

extension OnlinePreview on OnlineBook {
  Future<ChapterContent> displayChapter(
    Chapter chapter, {
    bool textOnly = false,
  }) {
    final text = _text;
    if (text != null && text.index != null) {
      return _during(() => text.read(chapter));
    }
    final kindle = text?.kindle;
    if (kindle != null &&
        (chapter.ordinal >= chapters.length ||
            chapters[chapter.ordinal].id != chapter.id)) {
      return _during(() => kindle.readChapter(chapter));
    }
    return display(chapter.ordinal, textOnly: textOnly);
  }

  // 显示请求直接加入原图任务。预读仍等原图，避免快速返回的预览把整册下载都启动。
  Future<ChapterContent> display(int index, {bool textOnly = false}) {
    final full = body(index, textOnly: textOnly);
    if (!account.baidu ||
        _images.isEmpty ||
        _disposed ||
        _aborted ||
        _invalid != null ||
        _assets.containsKey('res/${pictureAsset(chapters[index].id)}')) {
      return full;
    }
    final small = _previewFor(index);
    return Future.any<ChapterContent>([
      full,
      small.then<ChapterContent>((page) => page ?? full),
    ]);
  }

  // 只预取当前方向最近六张，调头、跳页时立即换掉未开始的工作。
  // 正在看的页可直接调用 _previewFor，不排在后面六张之后。
  void _previewAhead(int from, int step) {
    _nextPreviews.clear();
    for (var d = 1; d <= 6; d++) {
      final i = from + step * d;
      if (i < 0 || i >= count) break;
      if (!_smallJobs.containsKey(i) &&
          !_assets.containsKey('res/${pictureAsset(chapters[i].id)}')) {
        _nextPreviews.add(i);
      }
    }
    _fillPreviews();
  }

  void _fillPreviews() {
    while (!_aborted &&
        _invalid == null &&
        _previewing < 2 &&
        _nextPreviews.isNotEmpty) {
      final index = _nextPreviews.removeAt(0);
      if (_smallJobs.containsKey(index)) continue;
      _previewing++;
      _previewFor(index).whenComplete(() {
        _previewing--;
        _fillPreviews();
        _fillPictures();
      }).ignore();
    }
  }

  Future<ChapterContent?> _previewFor(int index) {
    return _smallJobs.putIfAbsent(index, () {
      final job = _preparePreview(index);
      late final Future<void> guard;
      guard = job
          .then<void>((_) {})
          .whenComplete(() => _inFlight.remove(guard));
      _inFlight.add(guard);
      return job;
    });
  }

  Future<ChapterContent?> _preparePreview(int index) async {
    try {
      final key = chapters[index].id;
      final path = 'res/${pictureAsset(key)}';
      final file = _images[names[index]]!;
      if ((file.size ?? 0) < 512 * 1024) return null;
      // 给已有本地分块先命中的机会，小图不进原图缓存，也不作为下载结果。
      await Future<void>.delayed(const Duration(milliseconds: 45));
      if (_aborted || _invalid != null || _assets.containsKey(path)) {
        return null;
      }
      final data = await (await _network).preview(file);
      if (data == null || _aborted || _assets.containsKey(path)) return null;
      final dim = sniffImageSize(data);
      if (dim.width < 64 || dim.height < 64) return null;
      final tmp = File(p.join(_session!.path, '$key.preview'));
      await tmp.writeAsBytes(data);
      if (_aborted || _invalid != null || _assets.containsKey(path)) {
        return null;
      }
      _smallFiles[path] = tmp.path;
      pictures!.updatePage(index, (
        id: key,
        width: dim.width,
        height: dim.height,
        doublePage: false,
        damaged: false,
      ));
      CloudOpeningTrace.mark('preview', index, data.length);
      return pictureChapter(key, [
        names[index],
        dim.width,
        dim.height,
        0,
      ], rtl: pictures!.rtl);
    } catch (_) {
      // 有的文件没有预览，原图请求仍会完成或给出真实错误。
      return null;
    }
  }
}
