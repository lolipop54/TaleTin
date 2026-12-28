part of 'opds_view.dart';

class _Detail extends StatelessWidget {
  const _Detail({
    required this.model,
    required this.book,
    required this.busy,
    required this.job,
    required this.open,
    required this.select,
  });
  final OpdsModel model;
  final OpdsBook book;
  final bool busy;
  final CloudDownload? job;
  final ValueChanged<OpdsFile> select;
  final Future<void> Function(
    OpdsEntry entry, {
    required bool online,
    bool update,
  })
  open;

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    final file = model.selected;
    final online = file != null && model.linked(book, file);
    final local = file != null && model.downloaded(book, file);
    final task = job ?? (file == null ? null : model.task(book, file));
    final downloading = task != null && !task.done;
    final choice = file == null ? null : OpdsEntry(book, file);
    final muted = TextStyle(
      color: colors.textSecondary,
      fontSize: 13,
      height: 1.5,
    );
    final titleStyle = TextStyle(
      color: colors.textPrimary,
      fontWeight: FontWeight.w600,
      fontSize: 15,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Cover(
              model: model,
              width: MediaQuery.sizeOf(context).width < 360 ? 88 : 110,
              title: book.title,
              author: book.author,
              url: book.cover ?? book.thumbnail,
              fallback: book.thumbnail,
              format: file?.format,
              online: online,
              local: local,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, style: titleStyle.copyWith(fontSize: 18)),
                  if (book.author.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(
                        book.author,
                        style: TextStyle(color: colors.actionPrimary),
                      ),
                    ),
                  for (final info in [
                    book.categories.join(' · '),
                    book.publisher,
                    [
                      book.language,
                      book.published.split('T').first,
                    ].where((v) => v.isNotEmpty).join(' · '),
                  ])
                    if (info.isNotEmpty) Text(info, style: muted),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (book.files.isEmpty)
          Text('没有可直接阅读或下载的文件', style: muted)
        else ...[
          Text('文件格式', style: titleStyle),
          const SizedBox(height: 8),
          Material(
            color: colors.surface,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(14),
            child: Column(
              children: [
                for (final option in book.files) _format(context, option),
              ],
            ),
          ),
        ],
        if (file != null && choice != null) ...[
          const SizedBox(height: 16),
          if (downloading)
            _Transfer(task: task)
          else
            Row(
              children: [
                Expanded(
                  child: GtButton.filled(
                    onPressed: busy ? null : () => open(choice, online: true),
                    child: Text(online ? '继续阅读' : '在线阅读'),
                  ),
                ),
                if (!file.streaming) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: GtButton.tonal(
                      onPressed: busy
                          ? null
                          : () => open(choice, online: false),
                      child: Text(local ? '打开本地书' : '下载到本地'),
                    ),
                  ),
                ],
              ],
            ),
          if (local && !downloading && !file.streaming)
            Align(
              alignment: Alignment.centerRight,
              child: GtButton(
                onPressed: busy
                    ? null
                    : () => open(choice, online: false, update: true),
                child: const Text('重新下载'),
              ),
            ),
        ],
        if (book.summary.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text('简介', style: titleStyle),
          const SizedBox(height: 8),
          Text(
            book.summary,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 14,
              height: 1.65,
            ),
          ),
        ],
      ],
    );
  }

  Widget _format(BuildContext context, OpdsFile option) {
    final colors = context.gtColors;
    final active = option == model.selected;
    final name = option.streaming ? '逐页阅读' : option.format.code.toUpperCase();
    final variants = book.files
        .where(
          (f) => f.format == option.format && f.streaming == option.streaming,
        )
        .toList();
    final tag = variants.length > 1
        ? option.title.isEmpty
              ? ' ${variants.indexOf(option) + 1}'
              : ' · ${option.title}'
        : '';
    return Semantics(
      selected: active,
      child: InkWell(
        onTap: busy ? null : () => select(option),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              GtIcon(
                active ? GtIcons.checkCircle : GtIcons.circle,
                size: 20,
                color: active ? colors.actionPrimary : colors.textMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$name$tag',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? colors.actionPrimary : colors.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (model.linked(book, option))
                GtIcon(
                  GtIcons.cloudDrive,
                  size: 18,
                  color: colors.actionPrimary,
                ),
              if (model.downloaded(book, option))
                GtIcon(GtIcons.check, size: 18, color: colors.actionPrimary),
              const SizedBox(width: 8),
              if (option.pages != null || option.size != null)
                Text(
                  option.streaming
                      ? '${option.pages} 页'
                      : CloudDownload.size(option.size!),
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Transfer extends StatelessWidget {
  const _Transfer({required this.task});
  final CloudDownload task;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: task,
    builder: (context, _) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                task.status,
                style: TextStyle(
                  color: context.gtColors.textSecondary,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                color: context.gtColors.actionPrimary,
                backgroundColor: context.gtColors.canvas,
                value: task.importing ? null : task.fraction,
              ),
            ],
          ),
        ),
        GtButton(onPressed: task.cancel, child: const Text('取消')),
      ],
    ),
  );
}
