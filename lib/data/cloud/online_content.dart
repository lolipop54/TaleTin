part of 'online_book.dart';

extension OnlineContent on OnlineBook {
  Future<ChapterSections?> sections(Chapter chapter) async {
    if (epub case final source?) {
      return _during(
        () => source.sections(
          chapter,
          () => source.chapter(chapter.ordinal, deferImages: true),
        ),
      );
    }
    if (_text?.kindle case final kindle?) {
      return _during(
        () => kindle.sections(chapter, () => displayChapter(chapter)),
      );
    }
    return _text?.sections(chapter);
  }

  Chapter _chapter(int i) {
    if (pdf != null) return pdfPageChapter(i, 1);
    final chapterId = epub != null
        ? names[i]
        : _text != null
        ? _text!.kindle?.chapterId(i) ?? 'txt-$i'
        : pictureId(names[i]);
    if (_zip != null && epub == null) {
      return pictureEntry(
        id: chapterId,
        index: i,
        path: names[i],
        info: _comic,
        cover: _frontCover,
        contentPath: 'content/1/$chapterId.json',
      );
    }
    return Chapter(
      id: chapterId,
      ordinal: i,
      title: label(i),
      contentPath: 'content/1/remote-$i.json',
      href: epub != null ? names[i] : _text?.kindle?.href(i),
      textLength:
          epub?.progressWeight(i) ?? _text?.kindle?.progressWeight(i) ?? 1,
      estimatedLength: hasText && epub?.fullIndex == null,
    );
  }

  List<TocNode> get toc => entry.ext == '.txt'
      ? textIndex?.toc ?? const []
      : _navigation ??= (_zip != null && epub == null
            ? pictureToc(chapters, _comic.bookmarks, _frontCover)
            : [
                for (final c in chapters)
                  TocNode(title: label(c.ordinal), chapterId: c.id),
              ]);

  Future<List<TocNode>> navigation() => _during(() async {
    final nodes = pdf != null
        ? await (_outline ??= _loadOutline())
        : await (epub?.navigation() ?? _text?.kindle?.navigation());
    // 迟到的简略目录不能重新覆盖已提交的完整目录。
    if (epub?.fullIndex case final complete?) return complete.toc;
    if (_text?.kindle?.indexedToc case final exact?) return exact;
    if (_pdfIndex.complete) return toc;
    if (!_aborted &&
        nodes != null &&
        nodes.isNotEmpty &&
        !identical(_navigation, nodes)) {
      _navigation = nodes;
      // 正式目录可能晚于首页。一次发布章名，保留章节 ID、正文和进度权重。
      if (hasText) {
        for (var i = 0; i < chapters.length; i++) {
          if (chapters[i].title != label(i)) chapters[i] = _chapter(i);
        }
      }
      if (_sessionContent._current != null) _sessionContent.changed();
    }
    return toc;
  });

  Future<List<TocNode>> _loadOutline() async {
    final document = pdf!.document;
    try {
      final nodes = await _pdfOutline();
      return pdfOutlineNodes(nodes, chapters, [
        for (final p in document.pages) p.height,
      ]);
    } catch (_) {
      _outline = null;
      rethrow;
    }
  }

  /// 同时请求正文、预排和目录缩略图时复用这一章。失败的请求可以重试。
  Future<ChapterContent> _body(int index, {required bool textOnly}) {
    if (_disposed || _aborted) return Future.error(const CloudError('书籍已关闭'));
    if (_invalid != null) return Future.error(_invalid!);
    if (textIndex != null) return _text!.chapter(index);
    final key = (index, pdf != null && textOnly);
    final previous = _bodies.remove(key);
    if (previous != null) return _bodies[key] = previous;
    final work = _loadBody(index, textOnly);
    _bodies[key] = work;
    // 保留当前页、预读窗口和换向时仍在传输的页，避免重复下载。
    if (_bodies.length > (pictures == null ? 8 : 24)) {
      _ready.remove(_bodies.keys.first.$1);
      _bodies.remove(_bodies.keys.first);
    }
    late final Future<void> pending;
    pending = work
        .then<void>(
          (_) {
            if (_disposed || !identical(_bodies[key], work)) return;
            _ready.add(index);
            if (_sinceSync.elapsed.inMinutes >= 1) {
              _sinceSync.reset();
              _connection?.mount?.sync().ignore();
            }
            if (hasText &&
                epub?.fullIndex == null &&
                _text?.kindle?.indexedChapters == null &&
                label(index) != chapters[index].title) {
              chapters[index] = _chapter(index);
            }
          },
          onError: (Object _) {
            if (identical(_bodies[key], work)) _bodies.remove(key);
          },
        )
        .whenComplete(() => _inFlight.remove(pending));
    _inFlight.add(pending);
    return work;
  }

  Future<ChapterContent> _loadBody(int index, bool textOnly) async {
    CloudOpeningTrace.mark('chapter', index);
    if (epub != null) return epub!.chapter(index);
    if (_text != null) return _text!.chapter(index);
    if (pdf != null) return _pdfContent(index, textOnly);
    final key = chapters[index].id;
    final path = 'res/${pictureAsset(key)}';
    if (!_assets.containsKey(path)) {
      final bytes = await image(index, 0);
      final dim = sniffImageSize(bytes);
      final target = File(p.join(_session!.path, '$key.img'));
      await target.writeAsBytes(bytes);
      _assets[path] = target.path;
      pictures!.updatePage(index, (
        id: key,
        width: dim.width,
        height: dim.height,
        doublePage: _comic.spreads.contains(index),
        damaged: false,
      ));
    }
    pictures!.pendingOriginal.remove(index);
    _smallJobs.remove(index);
    if (_smallFiles.remove(path) != null) {
      if (_visible == index) {
        final version = _imageKey(_images[names[index]]!);
        if (version != null) {
          _disk?.visibleImage = (key: version, original: _assets[path]!);
        }
      }
      pictures!.originalReady(index);
    }
    CloudOpeningTrace.mark('picture-ready', index);
    final size = pictures!.pages[index];
    return pictureChapter(key, [
      names[index],
      size.width,
      size.height,
      size.doublePage ? 1 : 0,
    ], rtl: pictures!.rtl);
  }

  Future<ChapterContent> _pdfContent(int index, bool textOnly) async {
    final file = pdf!;
    var content = await _pdfRaw(index);
    final scan = content.pdfScanImage?.resourcePath;
    if (scan != null) scanPages[scan] = index;
    if (textOnly) return content;
    if (content.pdfPage!.pendingPictures) {
      content = await preparePdfPagePictures(file, content);
    }
    for (final b in content.blocks) {
      final key = b.resourcePath;
      if (key == null || _assets.containsKey(key)) continue;
      final box = content.pdfPage!.blocks[b.id]!;
      final image = await file.render(
        index,
        (b.resourceWidth ?? 1280).clamp(256, 2048),
        box: box,
      );
      final target = File(p.join(_session!.path, p.posix.basename(key)));
      await target.writeAsBytes(image);
      _assets[key] = target.path;
    }
    return content;
  }
}
