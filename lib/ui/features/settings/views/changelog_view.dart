import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../domain/models/app_release.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/gt_tokens.dart';
import '../../../core/widgets/brush_section_title.dart';
import '../../../core/widgets/gt_app_bar.dart';
import '../../../core/widgets/gt_button.dart';
import '../../../core/widgets/gt_dialog_action.dart';
import '../view_models/update_view_model.dart';
import '../widgets/release_tile.dart';
import '../widgets/update_header.dart';
import '../widgets/windows_settings_layout.dart';

export '../view_models/update_view_model.dart' show changelogProvider;

class ChangelogView extends ConsumerWidget {
  const ChangelogView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final model = ref.watch(changelogProvider).requireValue;
    return Scaffold(
      appBar: GtAppBar.settings(
        title: const Text('检查更新'),
        actions: [
          GtButton(
            style: GtButton.headerActionStyle,
            onPressed: () => openReleaseLink(Uri.parse(releaseHome)),
            child: const Text('GitHub发布页', style: TextStyle(fontSize: 13)),
          ),
          const SizedBox(width: GtButton.headerActionEndGap),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: WindowsSettingsPane.contains(context)
                  ? double.infinity
                  : 760,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.f5): model.check,
                },
                child: Focus(
                  autofocus: model.target.windows,
                  child: UpdatePanel(model: model),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UpdatePanel extends StatefulWidget {
  const UpdatePanel({super.key, required this.model});
  final UpdateViewModel model;

  @override
  State<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<UpdatePanel> {
  UpdateViewModel get model => widget.model;
  final headers = <int, GlobalKey>{};
  final viewport = GlobalKey();
  late List<AppRelease> records;
  late final ScrollController scroll =
      ScrollController(
        initialScrollOffset: model.offset,
        keepScrollOffset: false,
      )..addListener(() {
        model.offset = scroll.offset;
      });
  int? highlighted;
  String? error;

  @override
  void initState() {
    super.initState();
    records = model.items;
    highlighted = model.update?.release.id;
    model.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && model.needsSync) model.check();
    });
  }

  @override
  void dispose() {
    model.removeListener(_changed);
    scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (model.error != null && model.error != error) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(model.error!)));
    }
    error = model.error;
    if (records == model.items && highlighted == model.update?.release.id) {
      return;
    }
    if (scroll.hasClients && scroll.offset > 0) _keepPosition();
    setState(() {
      records = model.items;
      highlighted = model.update?.release.id;
      final ids = records.map((item) => item.id).toSet();
      headers.removeWhere((id, _) => !ids.contains(id));
    });
  }

  double? _top(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    return box?.localToGlobal(Offset.zero).dy;
  }

  // 切换长日志、插入新版本后，让原来可见的标题仍然停在相同位置。
  void _keepPosition([int? selected]) {
    final top = _top(viewport);
    if (top == null) return;
    int? anchor = selected;
    if (anchor == null) {
      for (final item in records) {
        final y = _top(headers[item.id]);
        if (y == null) continue;
        if (y > top && anchor != null) break;
        anchor = item.id;
      }
    }
    final before = _top(headers[anchor]);
    if (before == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final after = _top(headers[anchor]);
      if (after == null) return;
      final dy = (scroll.offset + after - before).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      );
      if ((scroll.offset - dy).abs() > .5) scroll.jumpTo(dy);
    });
  }

  Future<void> _action() async {
    if (model.package != null) {
      await model.export();
      return;
    }
    final available = model.update;
    if (available == null || model.phase == UpdatePhase.offline) {
      await model.check();
      return;
    }
    final asset = model.target.windows
        ? await showDialog<ReleaseAsset>(
            context: context,
            builder: (dialog) => GtDialog(
              kind: GtDialogKind.download,
              title: const Text('下载更新'),
              actions: [
                for (final package in available.packages)
                  GtDialogAction(
                    label: package.name.toLowerCase().endsWith('.exe')
                        ? '安装版 EXE'
                        : '便携版 ZIP',
                    role: GtDialogActionRole.primary,
                    onPressed: () => Navigator.pop(dialog, package),
                  ),
              ],
            ),
          )
        : available.packages.single;
    if (mounted && asset != null) await model.download(asset);
  }

  Future<bool> _confirmPermission() async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (dialog) => GtDialog(
            kind: GtDialogKind.confirm,
            title: const Text('允许安装应用'),
            content: const Text('需要在系统设置中允许 TaleTin 安装应用。也可以返回后导出安装包。'),
            actions: [
              GtDialogAction(
                label: '取消',
                onPressed: () => Navigator.pop(dialog, false),
              ),
              GtDialogAction(
                label: '去设置',
                role: GtDialogActionRole.primary,
                onPressed: () => Navigator.pop(dialog, true),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.gtColors;
    return LayoutBuilder(
      builder: (context, b) {
        final compact = b.maxHeight < 360;
        final title = Align(
          alignment: Alignment.centerLeft,
          child: const BrushSectionTitle('更新日志'),
        );
        final history = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (records.isEmpty)
              Center(
                child: Text('暂时无法获取更新日志', style: GtText.body(c.textMuted)),
              ),
            for (final item in records)
              ReleaseTile(
                key: ValueKey(item.id),
                headerKey: headers.putIfAbsent(item.id, () => GlobalKey()),
                item: item,
                store: model.store,
                open: model.expanded == item.id,
                highlighted: highlighted == item.id,
                onPressed: () {
                  _keepPosition(item.id);
                  setState(
                    () => model.expanded = model.expanded == item.id
                        ? null
                        : item.id,
                  );
                },
              ),
          ],
        );
        final tiny = b.maxHeight < 240;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 进度只更新版本卡片，长篇 Markdown 无需跟着每个分块重排。
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: b.maxHeight * (tiny ? .66 : .8),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: SizedBox(
                  width: b.maxWidth,
                  child: ListenableBuilder(
                    listenable: model,
                    builder: (context, _) => UpdateHeader(
                      model: model,
                      compact: compact,
                      check: _action,
                      install: () => model.install(_confirmPermission),
                    ),
                  ),
                ),
              ),
            ),
            if (!tiny) ...[
              SizedBox(height: compact ? 8 : 22),
              title,
              SizedBox(height: compact ? 0 : 6),
            ],
            Expanded(
              child: RefreshIndicator(
                key: viewport,
                onRefresh: model.check,
                child: SingleChildScrollView(
                  key: const ValueKey('history'),
                  controller: scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(top: 8, bottom: 24),
                  child: tiny ? Column(children: [title, history]) : history,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
