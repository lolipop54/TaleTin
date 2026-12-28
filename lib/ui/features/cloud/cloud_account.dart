import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../data/cloud/cloud_store.dart';
import '../../../platform/channels/windows_app_storage.dart';
import '../../../data/cloud/downloads.dart';
import '../../../data/cloud/openlist.dart';
import '../../../data/cloud/opds/opds_urls.dart';
import '../../../data/cloud/webdav.dart';
import '../../core/theme/gt_tokens.dart';
import '../../core/widgets/gt_button.dart';
import '../../core/widgets/gt_icon.dart';
import '../../core/widgets/gt_dialog_action.dart';
import 'cloud_model.dart';

Future<BaiduGrant?> loginBaidu(BuildContext context) async {
  final value = await Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (route) =>
          BaiduLogin(onDone: (value) => Navigator.pop(route, value)),
    ),
  );
  if (value == null) return null;
  return parseBaiduCallback(value) ?? (throw const CloudError('无法完成百度授权'));
}

class AccountEditor extends StatefulWidget {
  const AccountEditor(
    this.model, {
    super.key,
    this.account,
    required this.baidu,
    this.opds = false,
  });
  final CloudModel model;
  final CloudAccount? account;
  final bool baidu;
  final bool opds;
  @override
  State<AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<AccountEditor> {
  late final name = TextEditingController(
    text:
        widget.account?.label ??
        widget.model.nextName(widget.baidu, opds: widget.opds),
  );
  late final address = TextEditingController(text: widget.account?.url);
  late final user = TextEditingController(text: widget.account?.username);
  late final password = TextEditingController(text: widget.account?.password);
  String? error;
  bool busy = false;
  @override
  void dispose() {
    for (final field in [name, address, user, password]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> save({bool login = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final label = name.text.trim();
      if (label.isEmpty) throw const CloudError('请输入账号名称');
      final original = widget.account;
      if (login) {
        final grant = await loginBaidu(context);
        if (!mounted || grant == null) return;
        user.text = grant.access;
        password.text = grant.refresh;
      }
      final url = widget.opds
          ? opdsRoot(address.text).toString()
          : widget.baidu
          ? ''
          : davRoot(address.text).toString();
      if (widget.opds &&
          original != null &&
          Uri.parse(original.url).origin != Uri.parse(url).origin) {
        throw const CloudError('更换服务器请添加新书库，以免关联到其他书籍');
      }
      if (!widget.baidu && user.text.contains(':')) {
        throw const CloudError('用户名不能包含冒号');
      }
      final candidate = CloudAccount(
        id: original?.id,
        label: label,
        baidu: widget.baidu,
        kind: widget.opds ? CloudKind.opds : null,
        url: url,
        username: user.text.trim(),
        password: password.text,
      );
      await widget.model.save(candidate);
      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => error = cloudMessage(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => GtDialog(
        kind: GtDialogKind.delete,
        title: Text('移除「${widget.account!.label}」及在线书籍和记录？'),
        actions: [
          GtDialogAction(
            label: '取消',
            onPressed: () => Navigator.pop(context, false),
          ),
          GtDialogAction(
            label: '移除',
            role: GtDialogActionRole.danger,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.model.remove(widget.account!.id);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = cloudMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.gtColors;
    Widget field(
      TextEditingController controller,
      String text, {
      bool secret = false,
      bool locked = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextField(
        controller: controller,
        enabled: !busy && !locked,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: text,
          border: const OutlineInputBorder(),
        ),
      ),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: colors.canvas,
        appBar: AppBar(
          title: Text(
            widget.opds
                ? 'OPDS'
                : widget.baidu
                ? '百度网盘'
                : 'WebDAV',
          ),
          backgroundColor: colors.canvas,
          leading: GtButton.icon(
            onPressed: busy ? null : () => Navigator.pop(context),
            icon: GtIcon(
              GtIcons.cloudBack,
              size: 22,
              color: busy ? colors.textMuted : colors.textPrimary,
            ),
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  field(name, widget.opds ? '书库名称' : '账号名称'),
                  if (!widget.baidu) ...[
                    field(
                      address,
                      widget.opds ? '书库地址' : '服务器地址',
                      locked: !widget.opds && widget.account != null,
                      secret: widget.opds && widget.account != null,
                    ),
                    field(user, '用户名', locked: widget.account != null),
                    field(password, '密码', secret: true),
                  ],
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        error!,
                        style: TextStyle(color: colors.danger),
                      ),
                    ),
                  if (busy) const LinearProgressIndicator(),
                  if (widget.baidu)
                    GtButton.filled(
                      onPressed: busy ? null : () => save(login: true),
                      child: Text(
                        widget.account == null ? '通过 OpenList 登录百度网盘' : '重新授权',
                      ),
                    ),
                  if (!widget.baidu || widget.account != null)
                    GtButton.tonal(
                      onPressed: busy ? null : () => save(),
                      child: const Text('保存并测试连接'),
                    ),
                  if (widget.account != null)
                    GtButton(
                      onPressed: busy ? null : remove,
                      child: Text(
                        '移除账号',
                        style: TextStyle(color: colors.danger),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 在同一个 WebView2 会话完成跳转。只接受授权服务根页面的回调。
class BaiduLogin extends StatefulWidget {
  const BaiduLogin({super.key, required this.onDone, this.visible = true});
  final ValueChanged<String?> onDone;
  final bool visible;
  @override
  State<BaiduLogin> createState() => _BaiduLoginState();
}

class _BaiduLoginState extends State<BaiduLogin> {
  bool finished = false;
  WebViewEnvironment? _environment;
  MethodChannel? _android;
  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) _createEnvironment();
  }

  Future<void> _createEnvironment() async {
    try {
      final root = windowsAppStorageRoot!;
      final env = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
          userDataFolder: '$root/baidu-webview',
        ),
      );
      if (!mounted) {
        await env.dispose();
        return;
      }
      setState(() => _environment = env);
    } catch (_) {
      if (mounted) widget.onDone('error');
    }
  }

  @override
  void didUpdateWidget(BaiduLogin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _android?.invokeMethod<void>('show').ignore();
    }
  }

  @override
  void dispose() {
    _environment?.dispose();
    super.dispose();
  }

  Future<void> androidLogin(int id) async {
    try {
      final channel = _android = MethodChannel('taletin/baidu/$id');
      if (widget.visible) await channel.invokeMethod<void>('show');
      if (!mounted) return;
      final result = await channel.invokeMethod<String>(
        'login',
        baiduStart.toString(),
      );
      if (mounted && !finished) {
        finished = true;
        widget.onDone(result);
      }
    } catch (_) {
      if (mounted && !finished) {
        finished = true;
        widget.onDone('error');
      }
    }
  }

  bool capture(String? url) {
    if (finished || !mounted) return true;
    if (url == null || !url.startsWith('https://api.oplist.org/#')) {
      return false;
    }
    finished = true;
    widget.onDone(url);
    return true;
  }

  Future<void> loaded(InAppWebViewController controller, WebUri? url) async {
    if (capture(url?.toString()) || url?.host != 'api.oplist.org') return;
    try {
      final saved = await controller.evaluateJavascript(
        source: 'window.taleTinCallback || location.href',
      );
      if (capture(saved?.toString()) || url?.path != baiduStart.path) return;
      final raw = await controller.evaluateJavascript(
        source: 'document.body.innerText',
      );
      final target = Uri.parse(jsonDecode(raw as String)['text'] as String);
      if (target.scheme != 'https' || !target.host.endsWith('.baidu.com')) {
        throw const FormatException();
      }
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(target.toString())),
      );
    } catch (_) {
      if (mounted && !finished) {
        finished = true;
        widget.onDone('error');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: GtButton.icon(
        onPressed: () => widget.onDone(null),
        icon: GtIcon(
          GtIcons.cloudClose,
          size: 22,
          color: context.gtColors.textPrimary,
        ),
      ),
      title: const Text('百度网盘授权'),
    ),
    body: Platform.isAndroid
        ? AndroidView(
            viewType: 'taletin/baidu',
            gestureRecognizers: {
              Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
            },
            onPlatformViewCreated: androidLogin,
          )
        : _environment == null
        ? const SizedBox.expand()
        : InAppWebView(
            webViewEnvironment: _environment,
            initialSettings: InAppWebViewSettings(incognito: true),
            initialUrlRequest: URLRequest(url: WebUri(baiduStart.toString())),
            initialUserScripts: UnmodifiableListView([
              UserScript(
                source: 'if (location.origin==="https://api.oplist.org" && location.pathname==="/" && location.hash) window.taleTinCallback=location.href;',
                injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
              ),
            ]),
            onLoadStart: (_, url) {
              capture(url?.toString());
            },
            onLoadStop: loaded,
            onUpdateVisitedHistory: (_, url, _) {
              capture(url?.toString());
            },
          ),
  );
}
