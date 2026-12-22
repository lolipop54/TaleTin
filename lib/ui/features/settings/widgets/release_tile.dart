import 'dart:typed_data';

import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:taletin/ui/core/theme/app_theme.dart';
import 'package:taletin/ui/core/theme/gt_tokens.dart';
import 'package:taletin/ui/core/widgets/gt_button.dart';
import 'package:taletin/ui/core/widgets/gt_icon.dart';

import '../../../../data/services/release_notes.dart';
import '../../../../data/services/update_store.dart';
import '../../../../domain/models/app_release.dart';

Future<void> openReleaseLink(Uri uri) async {
  if (uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

class ReleaseTile extends StatelessWidget {
  const ReleaseTile({
    super.key,
    required this.item,
    required this.store,
    required this.headerKey,
    required this.open,
    required this.highlighted,
    required this.onPressed,
  });
  final AppRelease item;
  final Key headerKey;
  final UpdateStore store;
  final bool open, highlighted;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) {
    final c = context.gtColors, theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = c.actionPrimary;
    final shape = BorderRadius.circular(13);
    final titleColor = open ? primary : c.textPrimary;
    final style = GtText.body(c.textSecondary)
        .copyWith(fontSize: 14, height: 1.6);
    final notes = open ? ReleaseNotes(item.body) : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: isDark ? c.surface : Colors.white,
        borderRadius: shape,
        border: Border.all(
          color: open
              ? primary.withValues(alpha: .47)
              : c.borderSubtle.withValues(
                  alpha: theme.scaffoldBackgroundColor == c.surface
                      ? 0.72
                      : 0.4,
                ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .026),
            offset: const Offset(0, 2),
            blurRadius: 4,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GtButton.raw(
            key: headerKey,
            onPressed: onPressed,
            borderRadius: shape,
            child: Container(
              constraints: const BoxConstraints(minHeight: 58),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.version,
                              style: TextStyle(
                                color: titleColor,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                height: 1.4,
                              ),
                            ),
                            if (highlighted) ...[
                              const SizedBox(width: 9),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: primary.withValues(alpha: .12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '新版',
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.4,
                                    color: primary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          item.date,
                          style: TextStyle(
                            color: c.textMuted,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  RotatedBox(
                    quarterTurns: open ? 2 : 0,
                    child: GtIcon(
                      GtIcons.chevronDown,
                      size: 19,
                      color: open ? primary : c.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(color: c.borderSubtle.withValues(alpha: .7)),
                  const SizedBox(height: 14),
                  if (item.body.trim().isEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: GtButton(
                        onPressed: () => openReleaseLink(item.page),
                        child: const Text('查看原文'),
                      ),
                    )
                  else
                    MarkdownBody(
                      data: notes!.text,
                      key: ValueKey('details-${item.id}'),
                      onTapLink: (_, href, _) {
                        final uri = Uri.tryParse(href ?? '');
                        if (uri != null) openReleaseLink(uri);
                      },
                      imageBuilder: (uri, _, alt) => _ReleaseImage(
                        key: ValueKey(uri),
                        uri: uri,
                        store: store,
                        ratio: notes.ratios[uri],
                        alt: alt,
                        page: item.page,
                      ),
                      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                        p: style,
                        h3: GtText.sectionTitle(c.textPrimary)
                            .copyWith(fontWeight: FontWeight.w700),
                        listBullet: style.copyWith(
                          color: primary,
                          fontSize: 16,
                          height: 1.4,
                        ),
                        listIndent: 18,
                        a: style.copyWith(
                          color: primary,
                          fontWeight: FontWeight.w600,
                        ),
                        blockSpacing: 9,
                        textScaler: MediaQuery.textScalerOf(context),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ReleaseImage extends StatefulWidget {
  const _ReleaseImage({
    super.key,
    required this.uri,
    required this.store,
    required this.ratio,
    required this.alt,
    required this.page,
  });
  final Uri uri, page;
  final String? alt;
  final double? ratio;
  final UpdateStore store;
  @override
  State<_ReleaseImage> createState() => _ReleaseImageState();
}

class _ReleaseImageState extends State<_ReleaseImage> {
  late final Future<Uint8List> bytes = widget.store.image(widget.uri);
  @override
  Widget build(BuildContext context) {
    final asset = widget.store.images[widget.uri.toString()];
    Widget unavailable() => Center(
      child: GtButton(
        onPressed: () => openReleaseLink(widget.page),
        child: const Text('查看原文'),
      ),
    );
    Widget show(ImageProvider provider) => Image(
      image: ResizeImage.resizeIfNeeded(1080, null, provider),
      fit: BoxFit.contain,
      semanticLabel: widget.alt,
      errorBuilder: (_, _, _) => unavailable(),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: AspectRatio(
        aspectRatio: widget.ratio ?? 1,
        child: asset != null
            ? show(ExactAssetImage(asset))
            : FutureBuilder<Uint8List>(
                future: bytes,
                builder: (context, result) {
                  if (result.hasError) return unavailable();
                  if (!result.hasData) return const SizedBox.shrink();
                  return show(MemoryImage(result.requireData));
                },
              ),
      ),
    );
  }
}
