/// 脚注气泡：点正文里的脚注标记（如 `[1]`）时不直接跳页，先展示脚注内容，
/// 有书内目标时右下角提供“跳转”。
///
/// 注释取自链接目标或多看图标自身的 alt。
library;

import 'dart:async';

import '../../../../data/services/publication_documents.dart';
import '../view_models/reader_view_model.dart';

import 'reader_link_ink.dart';

import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/di/app_providers.dart';
import '../../../../core/diagnostics/app_errors.dart';
import '../../../../core/diagnostics/reader_work_trace.dart';
import '../../../../domain/models/book_document.dart';
import '../../../../domain/repositories/chapter_content_repository.dart';
import '../../../../engine/layout/layout_options.dart';
import '../../../../engine/layout/measured_text_geometry.dart';
import '../../../../engine/layout/publication_font_set.dart';
import '../../../../engine/parsers/epub/footnote_content.dart';
import '../../../../engine/parsers/epub/footnote_typography.dart';
import '../../../../engine/styles/chapter_styler.dart';

import '../../../core/theme/reading_theme.dart';
import '../view_models/original_layout_controller.dart';
import '../view_models/reader_session_view_model.dart';
import 'thought_popover.dart';

export '../../../../engine/parsers/epub/footnote_content.dart';
export 'reader_link_hit.dart';

final _pendingNotes = Expando<Object>();

/// 共用书内链接处理：脚注先弹气泡，普通链接直接定位到正文或目录目标。
///
/// 成功返回 true；找不到目标章节、锚点或文字时返回 false（调用方提示）。
Future<bool> openReaderLink(
  BuildContext context, {
  required WidgetRef ref,
  required String bookId,
  required List<Chapter> chapters,
  required String link,
  required bool footnote,
  String? numberedNote,
  required Offset anchor,
  required ReadingTheme theme,
  LayoutOptions? readingOptions,
  bool allowBackLink = true,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final repo = container.exists(chapterContentRepositoryProvider)
      ? ref.read(chapterContentRepositoryProvider)
      : null;
  final active = activeDocuments(repo, bookId);
  final task = _resolveReaderLink(
    context,
    ref: ref,
    bookId: bookId,
    chapters: chapters,
    link: link,
    footnote: footnote,
    numberedNote: numberedNote,
    anchor: anchor,
    theme: theme,
    readingOptions: readingOptions,
    allowBackLink: allowBackLink,
    active: active,
  );
  if (active == null || !allowBackLink) return task;
  // 点击已经命中了链接。网络和弹窗的生命周期不能占住本页翻页手势。
  unawaited(
    task.then((shown) {
      if (!shown &&
          context.mounted &&
          identical(activeDocuments(repo, bookId)?.identity, active.identity)) {
        ref
            .read(readerProvider.notifier)
            .showNotice(footnote ? '没有找到脚注内容' : '书内链接读取失败，请重试');
      }
    }),
  );
  return true;
}

Future<bool> _resolveReaderLink(
  BuildContext context, {
  required WidgetRef ref,
  required PublicationDocuments? active,
  required String bookId,
  required List<Chapter> chapters,
  required String link,
  required bool footnote,
  String? numberedNote,
  required Offset anchor,
  required ReadingTheme theme,
  LayoutOptions? readingOptions,
  bool allowBackLink = true,
}) async {
  final hash = link.lastIndexOf('#');
  var entryPath = hash < 0 ? link : link.substring(0, hash);
  final fragment = hash < 0 ? '' : link.substring(hash + 1);
  if (footnote && fragment.isEmpty) return false;
  final navigator = Navigator.of(context);
  final request = Object();
  _pendingNotes[navigator] = request;
  final sessionProvider = readerSessionProvider(bookId);
  final hasSession =
      readingOptions != null &&
      ProviderScope.containerOf(context, listen: false).exists(sessionProvider);
  final initial = hasSession ? ref.read(sessionProvider).value : null;
  bool current() {
    if (!context.mounted ||
        !identical(_pendingNotes[navigator], request) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    if (initial == null) return true;
    final active = ref.read(sessionProvider).value;
    return active != null &&
        active.book.contentVersion == initial.book.contentVersion &&
        active.chapterIndex == initial.chapterIndex &&
        active.pageIndex == initial.pageIndex &&
        active.scrollAnchor == initial.scrollAnchor &&
        active.viewportSignature == initial.viewportSignature;
  }

  // 本次查询期间保留原书服务；气泡关闭后再释放
  final subscription = active == null
      ? ref.listenManual(originalLayoutProvider(bookId), (_, _) {})
      : null;
  try {
    final docs =
        active ??
        PublicationDocuments.fromSession(
          (await ref.read(originalLayoutProvider(bookId).future)).source,
        );
    entryPath = await docs.target?.call(entryPath, fragment) ?? entryPath;
    final ordinal = docs.ordinal(entryPath);
    if (ordinal == null && !footnote) return false;
    if (ordinal != null && ordinal >= chapters.length) return false;
    final document = docs.document;

    if (!current()) return true;
    if (!footnote) {
      if (ordinal == null) return false;
      await docs.prepare?.call(ordinal);
      if (!current()) return true;
      await ref
          .read(readerSessionProvider(bookId).notifier)
          .goToChapterFromToc(
            chapters[ordinal].id,
            anchorId: fragment.isEmpty ? null : fragment,
            exactLink: true,
          );
      ReaderLinkInk.forBook(bookId).visit(link);
      return true;
    }
    final originalOptions =
        readingOptions?.settings.useBookFontsInSimplified == true
        ? readingOptions
        : null;
    StyledFootnote? styled;
    if (originalOptions != null && docs.styled != null) {
      try {
        final env = (
          width: originalOptions.contentWidth,
          height: originalOptions.contentHeight,
          fontSize: originalOptions.settings.fontSize,
          dark: originalOptions.cssDark,
        );
        styled = await traceReaderWork(
          'footnote.styles',
          () => docs.styled!(entryPath, fragment, numberedNote, env),
        );
      } on ContentFailure {
        rethrow;
      } on Object catch (error, stack) {
        AppErrors.report(error, stack, operation: '读取注释字体样式', notify: false);
      }
    }
    if (!current()) return true;
    final html = styled == null ? await document(entryPath) : null;
    var backHref = styled?.backHref;
    final content = styled != null
        ? (text: styled.text, backLink: styled.backLink)
        : html == null
        ? (text: null, backLink: false)
        : footnoteContent(
            html,
            fragment,
            numberedNote: numberedNote,
            onNumberedBacklink: (href) => backHref = href,
          );
    var mismatchedBacklink = false;
    if (backHref case final href?) {
      final back = numberedNoteTarget(entryPath, href);
      final source = back == null
          ? null
          : back.$1 == entryPath
          ? html ?? await document(entryPath)
          : await document(back.$1);
      mismatchedBacklink =
          source == null ||
          !numberedNoteReferenceMatches(
            source,
            back!.$1,
            back.$2,
            numberedNote!,
            entryPath,
            fragment,
          );
    }
    if (!current()) return true;
    if (content.backLink || mismatchedBacklink) {
      if (!allowBackLink || ordinal == null) return false;
      // 点的是注释里的“返回正文”链接：按普通书内跳转回原位置，并保留返回原进度
      await ref
          .read(readerSessionProvider(bookId).notifier)
          .goToChapterFromToc(
            chapters[ordinal].id,
            anchorId: fragment,
            exactLink: true,
          );
      ReaderLinkInk.forBook(bookId).visit(link);
      return true;
    }
    if (content.text == null) return false;
    var fonts = PublicationFontSet.empty;
    if (styled != null && styled.faces.isNotEmpty) {
      final note = styled;
      fonts = await traceReaderWork(
        'footnote.fonts',
        () => ref
            .read(publicationFontLoaderProvider)
            .prepareForFamilies(
              bookId,
              note.faces,
              note.ranges.expand((range) => range.families ?? const <String>[]),
              source: docs.identity,
            ),
      );
    }
    if (!context.mounted || !current()) return true;
    ReaderLinkInk.forBook(bookId).visit(link);
    await showFootnotePopover(
      context,
      anchor: Rect.fromCenter(center: anchor, width: 1, height: 1),
      theme: theme,
      text: content.text!,
      readingOptions: readingOptions,
      fonts: fonts,
      fontRanges: styled?.ranges ?? const [],
      onJump: ordinal == null
          ? null
          : () {
              ref
                  .read(readerSessionProvider(bookId).notifier)
                  .goToChapterFromToc(
                    chapters[ordinal].id,
                    anchorId: fragment,
                    exactLink: true,
                  );
            },
    );
    return true;
  } on Object {
    return false;
  } finally {
    subscription?.close();
  }
}

/// 图片脚注优先查注释；找不到文字时交回图片查看流程。
Future<bool> openReaderImageNote(
  BuildContext context, {
  required WidgetRef ref,
  required String bookId,
  required List<Chapter> chapters,
  required String? link,
  String? noteText,
  required Offset point,
  required ReadingTheme theme,
  LayoutOptions? readingOptions,
  ChapterContent? imageChapter,
  String? imageBlockId,
  InlineImagePlacement? sourceImage,
  int sourceOffset = 0,
}) async {
  if (link == null && noteText == null) return false;
  final box = context.findRenderObject()! as RenderBox;
  if (link == null) {
    // 这类注释全文就在图标上，打开气泡时无需读取目标章节。
    _pendingNotes[Navigator.of(context)] = Object();
    final text = noteText!.trim();
    List<String>? families;
    if (readingOptions?.settings.useBookFontsInSimplified == true &&
        imageChapter != null) {
      final block = imageChapter.blocks
          .where((b) => b.id == imageBlockId)
          .firstOrNull;
      if (block != null) {
        final image = sourceImage == null
            ? null
            : block.inlineImages
                  .where(
                    (image) =>
                        image.offset == sourceImage.offset + sourceOffset &&
                        image.resourcePath == sourceImage.resourcePath,
                  )
                  .firstOrNull;
        final styles = ChapterStyler.layoutTableOf(imageChapter);
        families =
            styles[image?.styleId ?? 0].text.fontFamilies ??
            styles[block.styleId ?? 0].text.fontFamilies;
      }
    }
    await showFootnotePopover(
      context,
      anchor: Rect.fromCenter(
        center: box.localToGlobal(point),
        width: 1,
        height: 1,
      ),
      theme: theme,
      text: text,
      readingOptions: readingOptions,
      fonts: readingOptions?.publicationFonts ?? PublicationFontSet.empty,
      fontRanges: families == null
          ? const []
          : [
              (
                start: 0,
                end: text.length,
                families: families,
                weight: null,
                italic: null,
              ),
            ],
    );
    return true;
  }
  return openReaderLink(
    context,
    ref: ref,
    bookId: bookId,
    chapters: chapters,
    link: link,
    footnote: true,
    anchor: box.localToGlobal(point),
    theme: theme,
    readingOptions: readingOptions,
    allowBackLink: false,
  );
}

/// 有目标时提供“跳转”，只有注释文字时省去底部按钮行。
Future<void> showFootnotePopover(
  BuildContext context, {
  required Rect anchor,
  required ReadingTheme theme,
  required String text,
  LayoutOptions? readingOptions,
  PublicationFontSet fonts = PublicationFontSet.empty,
  List<FootnoteFontRange> fontRanges = const [],
  VoidCallback? onJump,
}) => showThoughtPopover(
  context,
  anchor: anchor,
  body: text,
  theme: theme,
  title: '脚注',
  buildBody: readingOptions == null
      ? null
      : (style) {
          final base = readingOptions.textStyleFor(BlockKind.footnote);
          final body = style.copyWith(
            inherit: false,
            fontFamily: base.fontFamily ?? 'sans-serif',
            fontWeight: base.fontWeight,
          );
          if (fontRanges.isEmpty) return TextSpan(text: text, style: body);
          var offset = 0;
          final children = <TextSpan>[];
          for (final range in fontRanges) {
            if (range.start > offset) {
              children.add(TextSpan(text: text.substring(offset, range.start)));
            }
            final weight = range.weight;
            final authorWeight =
                weight == null || readingOptions.settings.fontWeight != 400
                ? body.fontWeight
                : FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)];
            final run = body.copyWith(
              fontWeight: authorWeight,
              fontStyle: range.italic == true
                  ? FontStyle.italic
                  : FontStyle.normal,
            );
            children.add(
              TextSpan(
                text: text.substring(range.start, range.end),
                style: fonts.apply(run, range.families),
              ),
            );
            offset = range.end;
          }
          if (offset < text.length) {
            children.add(TextSpan(text: text.substring(offset)));
          }
          return TextSpan(style: body, children: children);
        },
  actionLabel: onJump == null ? null : '跳转',
  onAction: onJump == null
      ? null
      : () {
          Navigator.of(context).pop();
          onJump();
        },
);
