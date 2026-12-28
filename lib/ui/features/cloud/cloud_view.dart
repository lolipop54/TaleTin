import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/cloud/cloud_store.dart';
import '../../../data/cloud/downloads.dart';
import '../../../data/cloud/openlist.dart';
import '../../../data/cloud/webdav.dart';
import '../../../domain/models/book.dart';
import '../../core/theme/gt_tokens.dart';
import '../../core/widgets/gt_button.dart';
import '../../core/widgets/gt_icon.dart';
import '../bookshelf/widgets/invalid_book_dialog.dart';
import '../bookshelf/view_models/bookshelf_view_model.dart';
import 'cloud_account.dart';
import 'cloud_model.dart';
import 'opds_view.dart';

typedef CloudChoice = ({Book book, DavEntry? entry, String? image});

Future<void> showCloudSheet(
  BuildContext context,
  WidgetRef ref, {
  CloudDownload? download,
}) async {
  final CloudModel model;
  try {
    model = await ref.read(cloudProvider.future);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('网盘账号读取失败，请检查本机凭据')));
    }
    return;
  }
  if (!context.mounted) return;
  model.home();
  final inner = GlobalKey<NavigatorState>();
  final choice = await showModalBottomSheet<CloudChoice>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.gtColors.canvas,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    constraints: const BoxConstraints(maxWidth: 720),
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (sheet) => FractionallySizedBox(
      heightFactor: .87,
      child: NavigatorPopHandler<void>(
        onPopWithResult: (_) => inner.currentState?.maybePop(),
        child: Navigator(
          key: inner,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => CloudView(
              model,
              warmLogin: includeOpenList,
              initialDownload: download,
              onChoose: (value) => Navigator.pop(sheet, value),
            ),
          ),
        ),
      ),
    ),
  );
  if (!context.mounted || choice == null) return;
  final shelf = ref.read(bookshelfProvider.notifier);
  if (!ref.read(bookshelfProvider).permits(choice.book)) shelf.leavePrivate();
  await openShelfBook(
    context,
    ref,
    choice.book,
    remote: choice.entry,
    image: choice.image,
  );
}

/// 内层导航只负责登录和授权，目录、文件操作和下载状态都保留在当前面板。
class CloudView extends StatefulWidget {
  const CloudView(
    this.model, {
    super.key,
    required this.onChoose,
    this.warmLogin = false,
    this.login = loginBaidu,
    this.initialDownload,
  });
  final CloudDownload? initialDownload;
  final bool warmLogin;
  final Future<BaiduGrant?> Function(BuildContext) login;
  final CloudModel model;
  final ValueChanged<CloudChoice> onChoose;
  @override
  State<CloudView> createState() => _CloudViewState();
}

class _CloudViewState extends State<CloudView> {
  CloudModel get model => widget.model;
  int _intent = 0;
  bool _tasks = false, _saving = false;
  DavEntry? _chosen;
  String? _image, _failure;
  CloudDownload? _job;

  @override
  void initState() {
    super.initState();
    // 阅读页确认改为下载时，直接打开同一任务面板，下载完成后照常读本地书。
    final task = widget.initialDownload;
    if (task == null) return;
    _tasks = true;
    final intent = ++_intent;
    task.completed.then((book) {
      if (book != null && mounted && _tasks && intent == _intent) {
        widget.onChoose((book: book, entry: null, image: null));
      }
    });
  }

  bool _login = false;
  bool _discardWarm = false;
  int _attempt = 0;
  Completer<String?>? _pendingLogin;
  Future<BaiduGrant?> _newLogin() async {
    if (!widget.warmLogin) return widget.login(context);
    if (_pendingLogin != null) return null;
    final request = _pendingLogin = Completer<String?>();
    setState(() => _login = true);
    final result = await request.future;
    if (result == null) return null;
    return parseBaiduCallback(result) ??
        (throw const CloudError('百度授权未完成，请重新登录'));
  }

  void _finishLogin(String? result) {
    if (!mounted) return;
    final pending = _pendingLogin;
    // 隐藏准备期间不接受任何授权结果。页面失效、取消或登录完成后销毁本次会话。
    setState(() {
      _attempt++;
      _discardWarm = true;
      _login = false;
      _pendingLogin = null;
    });
    pending?.complete(result);
  }

  @override
  void dispose() {
    _pendingLogin?.complete(null);
    if (model.catalog != null || model.openingCatalog) model.closeCatalog();
    super.dispose();
  }

  Future<void> _edit(bool baidu, [CloudAccount? account]) async {
    if (baidu && account == null) {
      final grant = await _newLogin().catchError((Object e) {
        if (mounted) setState(() => _failure = cloudMessage(e));
        return null;
      });
      if (!mounted || grant == null) return;
      final candidate = CloudAccount(
        label: model.nextName(true),
        baidu: true,
      ).grant(grant);
      setState(() {
        _saving = true;
        _failure = null;
      });
      try {
        await model.save(candidate);
      } catch (e) {
        if (mounted) setState(() => _failure = cloudMessage(e));
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }
    setState(() => _failure = null);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => AccountEditor(
          model,
          baidu: baidu,
          account: account,
          opds: account?.opds ?? false,
        ),
      ),
    );
  }

  void _select(DavEntry entry, {String? image}) {
    setState(() {
      _chosen = entry;
      _failure = null;
      _image = image;
    });
  }

  Future<void> _open(
    CloudAccount account,
    DavEntry entry, {
    required bool link,
  }) async {
    if (_saving || _job != null) return;
    final intent = ++_intent;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      final Book? book;
      if (link) {
        book = await model.link(account, entry);
      } else if (account.opds &&
          model.downloads.tasks[account.key(entry.path)]?.book != null) {
        book = await model.downloads.localCopy(account, entry);
        if (book == null) throw const CloudError('本地书不可用，请重新下载');
      } else {
        final task = model.downloads.start(account, entry);
        if (mounted) setState(() => _job = task);
        book = await task.completed;
        if (task.error != null) throw CloudError(task.error!);
      }
      if (!mounted || intent != _intent || book == null) return;
      widget.onChoose((
        book: book,
        entry: link ? entry : null,
        image: link ? _image : null,
      ));
    } catch (e) {
      if (mounted && intent == _intent) {
        setState(() => _failure = cloudMessage(e));
      }
    } finally {
      if (mounted && intent == _intent) {
        setState(() {
          _saving = false;
          _job = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, model.downloads]),
    builder: (_, _) {
      final warm =
          widget.warmLogin &&
          !_discardWarm &&
          model.account == null &&
          !_tasks &&
          !model.loading &&
          !_saving;
      final attempt = _attempt;
      // 提前在同一个底部面板创建真实授权页，点击只切换可见性。
      return Stack(
        fit: StackFit.expand,
        children: [
          if (!_login) _page() else const SizedBox.shrink(),
          if (warm || _login)
            Offstage(
              offstage: !_login,
              child: PopScope(
                canPop: !_login,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped && _login) _finishLogin(null);
                },
                child: BaiduLogin(
                  key: ValueKey(_attempt),
                  visible: _login,
                  onDone: (result) {
                    // 旧页面刚关闭时到达的回调不能完成下一次登录。
                    if (_attempt == attempt) _finishLogin(result);
                  },
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _page() {
    if (!_tasks && model.catalog != null) {
      return OpdsView(
        browser: model.catalog!,
        home: model.home,
        showTasks: () => setState(() => _tasks = true),
        link: model.link,
        saveCover: model.covers?.saveImage,
        onChoose: widget.onChoose,
      );
    }
    final colors = context.gtColors;
    final account = model.account;
    final root = account == null;
    final chosen = _chosen;
    final canLeave =
        root && !_tasks && !model.loading && !_saving && chosen == null;
    void back() {
      if (_saving && _job == null) return;
      _intent++;
      setState(() {
        _failure = null;
        _job = null;
        _saving = false;
        if (chosen != null) {
          _chosen = null;
          _image = null;
        } else if (_tasks) {
          _tasks = false;
        } else if (canLeave) {
          Navigator.of(context, rootNavigator: true).pop();
        } else {
          model.up();
        }
      });
    }

    final tasks = model.downloads.tasks.values.toList().reversed.toList();
    final rows = root
        ? const <DavEntry>[]
        : model.files.where((e) => e.directory || e.book || e.image).toList();
    final images = rows.any((e) => !e.directory && e.image);
    final failure = _failure ?? model.error;
    return PopScope(
      canPop: canLeave,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: Scaffold(
        backgroundColor: colors.canvas,
        appBar: AppBar(
          backgroundColor: colors.canvas,
          scrolledUnderElevation: 0,
          leading: _icon(
            canLeave ? GtIcons.cloudClose : GtIcons.cloudBack,
            '返回',
            back,
          ),
          titleSpacing: 0,
          title: Text(
            chosen != null
                ? '打开方式'
                : _tasks
                ? '下载任务'
                : root
                ? '在线连接'
                : account.label,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (!_tasks && chosen == null) ...[
              if (!root) ...[
                _icon(
                  model.favorite ? GtIcons.cloudStarFilled : GtIcons.cloudStar,
                  '收藏目录',
                  () => model.toggle(account.id, model.path),
                  toolbarOffset: 7,
                ),
                _icon(
                  GtIcons.cloudRefresh,
                  '刷新',
                  () => model.browse(account, model.path),
                  toolbarOffset: 0,
                ),
              ],
              _icon(GtIcons.cloudDownloadSmall, '下载任务', () {
                _intent++;
                setState(() => _tasks = true);
              }, toolbarOffset: root ? null : -7),
            ],
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (!root && !_tasks && chosen == null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          model.path,
                          style: TextStyle(color: colors.textSecondary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (images)
                        GtButton(
                          onPressed: () =>
                              _select(DavEntry(model.path, directory: true)),
                          child: const Text('阅读图片集'),
                        ),
                    ],
                  ),
                ),
              if (failure != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(failure, style: TextStyle(color: colors.danger)),
                ),
              SizedBox(
                height: 2,
                child: (model.loading || _saving && _job == null) && !_tasks
                    ? const LinearProgressIndicator()
                    : null,
              ),
              Expanded(
                child: AbsorbPointer(
                  absorbing:
                      (model.loading || _saving && _job == null) && !_tasks,
                  child: chosen != null
                      ? _actions(account!, chosen)
                      : _tasks
                      ? tasks.isEmpty
                            ? const Center(child: Text('暂无下载任务'))
                            : ListView.builder(
                                itemCount: tasks.length,
                                itemBuilder: (_, i) => _transfer(tasks[i]),
                              )
                      : root
                      ? _accounts()
                      : rows.isEmpty
                      ? const Center(child: Text('此目录没有可阅读的文件'))
                      : ListView.builder(
                          key: PageStorageKey(account.key(model.path)),
                          itemCount: rows.length,
                          itemBuilder: (_, i) => _file(account, rows[i]),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actions(CloudAccount account, DavEntry entry) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          entry.path == '/' ? account.label : entry.name,
          style: TextStyle(color: context.gtColors.textPrimary, fontSize: 17),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        if (_job case final job?)
          _transfer(job)
        else if (_saving)
          const LinearProgressIndicator()
        else ...[
          _row(
            GtIcons.cloudDrive,
            '在线链接',
            () => _open(account, entry, link: true),
          ),
          if (!entry.directory)
            _row(
              GtIcons.cloudDownload,
              '下载到本地',
              () => _open(account, entry, link: false),
            ),
        ],
      ],
    );
  }

  Widget _accounts() {
    final accounts = model.store.accounts.values;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
      children: [
        for (final baidu in [false, if (includeOpenList) true])
          _row(
            baidu ? GtIcons.cloudDrive : GtIcons.cloudServer,
            baidu ? '百度网盘' : 'WebDAV',
            () {
              final existing = accounts.where(
                (a) => !a.opds && a.baidu == baidu,
              );
              // 百度供应商行和加号属于同一个新增入口。只有下方账号行进入已有目录。
              if (!baidu && existing.length == 1) {
                model.browse(existing.first, '/');
              } else {
                _edit(baidu);
              }
            },
            action: accounts.any((a) => !a.opds && a.baidu == baidu)
                ? _icon(GtIcons.cloudAdd, '添加账号', () => _edit(baidu))
                : _chevron(),
          ),
        _row(
          GtIcons.cloudBook,
          'OPDS',
          _addCatalog,
          action: accounts.any((a) => a.opds)
              ? _icon(GtIcons.cloudAdd, '添加书库', _addCatalog)
              : _chevron(),
        ),
        if (accounts.isNotEmpty) const SizedBox(height: 12),
        for (final a in accounts.where((a) => !a.baidu || includeOpenList)) ...[
          _row(
            GtIcons.cloudPerson,
            a.label,
            () => a.opds ? model.browseCatalog(a) : model.browse(a, '/'),
            subtitle: a.opds
                ? 'OPDS'
                : a.baidu
                ? '百度网盘'
                : 'WebDAV',
            action: _icon(GtIcons.cloudEdit, '编辑账号', () => _edit(a.baidu, a)),
          ),
          if (a.opds)
            for (final shelf in model.store.shelves(a.id).entries)
              Padding(
                padding: const EdgeInsets.only(left: 18),
                child: _row(
                  GtIcons.cloudFolder,
                  shelf.value,
                  () => model.browseCatalog(a, address: shelf.key),
                  action: _icon(
                    GtIcons.cloudStarFilled,
                    '取消收藏',
                    () => model.removeShelf(a, shelf.key),
                  ),
                ),
              )
          else
            for (final path in model.favorites(a.id))
              Padding(
                padding: const EdgeInsets.only(left: 18),
                child: _row(
                  GtIcons.cloudFolder,
                  path,
                  () => model.browse(a, path),
                  action: _icon(
                    GtIcons.cloudStarFilled,
                    '取消收藏',
                    () => model.toggle(a.id, path),
                  ),
                ),
              ),
        ],
      ],
    );
  }

  void _addCatalog() {
    setState(() => _failure = null);
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => AccountEditor(model, baidu: false, opds: true),
      ),
    );
  }

  Widget _file(CloudAccount account, DavEntry entry) {
    if (entry.directory) {
      return _row(GtIcons.cloudFolder, entry.name, () {
        _intent++;
        model.browse(account, entry.path);
      }, action: _chevron());
    }
    if (entry.image) {
      return _row(
        GtIcons.cloudImage,
        entry.name,
        () => _select(DavEntry(model.path, directory: true), image: entry.path),
      );
    }
    final task = model.downloads.tasks[account.key(entry.path)];
    if (task != null && !task.done) return _transfer(task);
    return _row(
      GtIcons.cloudBook,
      entry.name,
      () => _select(entry),
      subtitle: entry.size == null
          ? null
          : '${(entry.size! / 1048576).toStringAsFixed(2)} MB',
      action: _chevron(),
    );
  }

  Widget _transfer(CloudDownload task) => ListenableBuilder(
    listenable: task,
    builder: (_, _) => _row(
      GtIcons.cloudDownload,
      task.entry.name,
      null,
      subtitle: '${task.account.label} · ${task.status}',
      transfer: task,
      action: task.done
          ? GtButton(
              onPressed: () => _open(task.account, task.entry, link: false),
              child: Text(task.book != null ? '打开' : '重试'),
            )
          : _icon(GtIcons.cloudClose, '取消下载', task.cancel),
    ),
  );
  Widget _row(
    String icon,
    String name,
    VoidCallback? onTap, {
    String? subtitle,
    CloudDownload? transfer,
    Widget? action,
  }) {
    final colors = context.gtColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 6),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          onTap: onTap,
          leading: GtIcon(icon, color: colors.actionPrimary),
          title: Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textPrimary, fontSize: 16),
          ),
          subtitle: subtitle == null || subtitle.isEmpty
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      subtitle,
                      maxLines: transfer == null ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    if (transfer != null &&
                        !transfer.done &&
                        !transfer.importing)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: LinearProgressIndicator(
                          color: colors.actionPrimary,
                          backgroundColor: colors.actionPrimary.withValues(
                            alpha: .15,
                          ),
                          value: transfer.fraction,
                        ),
                      ),
                  ],
                ),
          trailing: action,
        ),
      ),
    );
  }

  // 箭头继承 ListTile 的前景色，跟随浅色、深色和禁用状态。
  Widget _chevron() => Builder(
    builder: (context) =>
        GtIcon(GtIcons.cloudChevron, color: IconTheme.of(context).color),
  );

  Widget _icon(
    String icon,
    String label,
    VoidCallback onTap, {
    double? toolbarOffset,
  }) => Semantics(
    label: label,
    button: true,
    child: GtButton.icon(
      onPressed: onTap,
      // 工具栏保持 48dp 点击范围。只把两端图案各向内移 7dp，视觉间距变为 41dp。
      style: toolbarOffset == null
          ? null
          : const ButtonStyle(tapTargetSize: MaterialTapTargetSize.padded),
      icon: Transform.translate(
        offset: Offset(toolbarOffset ?? 0, 0),
        child: GtIcon(icon, size: 22, color: context.gtColors.textPrimary),
      ),
    ),
  );
}
