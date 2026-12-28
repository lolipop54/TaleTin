part of 'online_book.dart';

/// 开书只拿第一屏的依赖。阅读页真正显示后，或独立搜索、听书时才补全索引。
extension _OnlineIndex on OnlineBook {
  Future<void> _prepareIndex() {
    if (_aborted || _invalid != null || !_sessionContent._needsScan) {
      return Future.value();
    }
    return _indexing ??= _during(
      () => withReadPriority(ReadPriority.indexing, _scan),
    ).whenComplete(() => _indexing = null);
  }

  Future<void> _scan() async {
    final session = _sessionContent;
    bool stopped() => _aborted || _invalid != null;
    session._retry?.cancel();
    if (session._failure != null) {
      session._failure = null;
      textIndexError = null;
      if (textIndex != null || _text?.kindle != null) {
        session.changed();
      } else {
        session._notifyProgress();
      }
    }
    try {
      if (epub case final source?) {
        await source.scan(
          _file!,
          stopped,
          onProgress: (done, total) {
            if (total > 0 && done < total) session._report(done / total);
          },
        );
        if (stopped() || source.fullIndex == null) return;
        chapters = source.fullIndex!.chapters;
        _navigation = source.fullIndex!.toc;
      } else if (_text?.kindle case final kindle?) {
        await kindle.scan(_file!, stopped, session._report);
        if (stopped() || kindle.indexedChapters == null) return;
        _prefetch?.cancel();
        _ahead.clear();
        _ready.clear();
        _bodies.clear();
        _visible = null;
        chapters = kindle.indexedChapters!;
        names = List.generate(chapters.length, kindle.title);
        _navigation = kindle.indexedToc;
      } else if (pdf != null) {
        await _scanPdf(() => stopped() || session._pdfOriginal);
        if (stopped() || !_pdfIndex.complete) return;
      } else {
        await _text?.startIndex(publishIndex);
        return;
      }
      session.changed();
      CloudOpeningTrace.mark('index-ready', chapters.length);
    } catch (error) {
      if (stopped()) return;
      if (error == changedFile) {
        _invalid = error;
        await _disk?.invalidate();
        if (!_aborted) {
          session.changed();
          onInvalid?.call(error);
        }
        return;
      }
      session._failure = error;
      if (textIndex != null) textIndexError = error;
      if (textIndex != null || _text?.kindle != null) {
        session.changed();
      } else {
        session._notifyProgress();
      }
      // 断网时保留已完成的部分。主动重试和定时重试共用同一项工作。
      if (isTemporaryRemoteError(error)) {
        session._retry = Timer(const Duration(seconds: 10), () {
          if (!stopped() && session._needsScan) unawaited(prepareIndex());
        });
      }
      CloudOpeningTrace.mark('index-failed');
    }
  }
}
