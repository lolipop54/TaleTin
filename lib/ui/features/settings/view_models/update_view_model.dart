import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../app/di/app_providers.dart';
import '../../../../data/services/github_releases.dart';
import '../../../../data/services/offline_dictionary.dart';
import '../../../../data/services/update_packages.dart';
import '../../../../data/services/update_export.dart';
import '../../../../data/services/update_store.dart';
import '../../../../domain/models/app_release.dart';
import '../../../../platform/channels/backup_documents.dart';
import '../../../../platform/channels/preset_fonts.dart';
import '../../../../platform/channels/update_installer.dart';
import 'app_information.dart';

UpdateTarget _target() {
  if (Platform.isWindows) return const UpdateTarget.windows();
  final abi = switch (Abi.current()) {
    Abi.androidArm => 'armeabi-v7a',
    Abi.androidArm64 => 'arm64-v8a',
    Abi.androidX64 => 'x86_64',
    _ => null,
  };
  return UpdateTarget.android(
    abi,
    PresetFonts.included == offlineDictionaryIncluded
        ? !PresetFonts.included
        : null,
  );
}

// 下载属于当前应用会话。页面关闭只解除监听，不中断传输。
final updatesProvider = Provider<UpdateViewModel>((ref) {
  final model = UpdateViewModel(
    UpdateStore(ref.watch(cacheRootPathProvider)),
    _target(),
  );
  ref.onDispose(model.dispose);
  return model;
});

final changelogProvider = FutureProvider.autoDispose<UpdateViewModel>((
  ref,
) async {
  final model = ref.watch(updatesProvider);
  final info = await ref.watch(appInformationProvider.future);
  await model.prepare(info, rootBundle.loadString);
  return model;
});

enum UpdatePhase {
  ready,
  checking,
  newer,
  checked,
  offline,
  downloading,
  downloaded,
  exported,
}

class UpdateViewModel extends ChangeNotifier {
  UpdateViewModel(
    this.store,
    this.target, {
    BackupDocuments? documents,
    UpdateInstaller? installer,
  }) : _documents = documents ?? BackupDocuments.forUpdate(),
       _installer = installer ?? UpdateInstaller();
  final UpdateStore store;
  final UpdateTarget target;
  final BackupDocuments _documents;
  final UpdateInstaller _installer;
  late ReleaseVersion version;
  late String installation;
  Future<void>? _preparing;
  Future<void>? _clearing;
  AvailableUpdate? update;
  VerifiedPackage? package;
  UpdatePhase phase = UpdatePhase.ready;
  PackageDownload? _download;
  double progress = 0;
  bool saving = false;
  String? error;
  bool _disposed = false;
  bool get busy =>
      saving ||
      _clearing != null ||
      phase == UpdatePhase.checking ||
      _download != null;
  bool get needsSync => store.synced != installation;
  List<AppRelease> get items => store.items;
  int? expanded;
  double offset = 0;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> prepare(
    Map<String, Object?> info,
    Future<String> Function(String) load,
  ) async {
    await _clearing;
    await (_preparing ??= _load(info, load));
  }

  Future<void> _load(
    Map<String, Object?> info,
    Future<String> Function(String) load,
  ) async {
    version = ReleaseVersion.installed(
      info['version'] as String,
      const String.fromEnvironment('GT_RELEASE_VERSION'),
    );
    installation = '$version+${info['build']}';
    await store.load(load);
    await _select();
  }

  Future<void> _select() async {
    update = target.find(version, store.items);
    try {
      package = await restorePackage(store.packages, update);
    } on FileSystemException {
      package = null;
    }
    phase = package != null
        ? UpdatePhase.downloaded
        : update != null
        ? UpdatePhase.newer
        : UpdatePhase.ready;
    if (!items.any((r) => r.id == expanded)) expanded = null;
  }

  Future<void> check() async {
    if (busy) return;
    phase = UpdatePhase.checking;
    error = null;
    _notify();
    try {
      await store.refresh(installation);
      await _select();
      if (update == null) phase = UpdatePhase.checked;
    } catch (e) {
      // 刷新失败不丢弃本地已经校验过的安装包。
      phase = package == null ? UpdatePhase.offline : UpdatePhase.downloaded;
      if (e is UpdateFailure) {
        error = e.message;
      } else if (package != null) {
        error = '检查失败，已保留下载的安装包';
      }
    } finally {
      _notify();
    }
  }

  Future<void> download(ReleaseAsset asset) async {
    final candidate = update;
    if (busy || candidate == null || !candidate.packages.contains(asset)) {
      return;
    }
    final task = _download = PackageDownload();
    phase = UpdatePhase.downloading;
    error = null;
    progress = 0;
    _notify();
    try {
      package = await task.run(store.packages, candidate.release, asset, (
        value,
      ) {
        progress = value;
        _notify();
      });
    } catch (e) {
      error = e is UpdateFailure
          ? e.message
          : e is FileSystemException
          ? '保存失败，请检查剩余空间'
          : '下载失败，请检查网络后重试';
    } finally {
      _download = null;
      phase = package == null ? UpdatePhase.newer : UpdatePhase.downloaded;
      _notify();
    }
  }

  void cancel() => _download?.cancel();

  Future<void> _usePackage(
    Future<void> Function(VerifiedPackage) action,
  ) async {
    final saved = package;
    if (saved == null || busy) return;
    saving = true;
    error = null;
    _notify();
    try {
      if (!await saved.intact()) {
        package = null;
        phase = UpdatePhase.newer;
        throw const UpdateFailure('安装包丢失或已损坏，请重新下载');
      }
      await action(saved);
    } catch (e) {
      error = e is UpdateFailure ? e.message : '操作失败，请重试';
    } finally {
      saving = false;
      _notify();
    }
  }

  Future<void> export() => _usePackage((saved) async {
    if (await saved.export(_documents)) phase = UpdatePhase.exported;
  });

  Future<void> install(Future<bool> Function() confirm) async {
    if (target.windows) return;
    await _usePackage((saved) async {
      final name = p.basename(saved.file.path);
      var result = await _installer.install(name);
      if (result == 'permission') {
        if (!await confirm()) return;
        if (!await _installer.requestSource()) {
          throw const UpdateFailure('未获安装授权，仍可导出安装包');
        }
        result = await _installer.install(name);
      }
      if (result != 'opened') {
        throw UpdateFailure(switch (result) {
          'package' => '安装包与当前应用的包名不同，无法覆盖安装',
          'signature' => '安装包签名与当前应用不同，无法覆盖安装。请使用相同签名的版本',
          'older' => '安装包的内部版本较低，无法覆盖安装',
          'invalid' => '无法识别安装包，请重新下载',
          _ => '无法启动系统安装器，仍可导出安装包',
        });
      }
    });
  }

  Future<void> clearCache() async {
    if (busy) return;
    try {
      _clearing = _clear();
      await _clearing;
    } finally {
      _clearing = null;
      _notify();
    }
  }

  Future<void> _clear() async {
    await _preparing;
    if (saving || _download != null || phase == UpdatePhase.checking) return;
    await store.clear();
    package = null;
    update = null;
    expanded = null;
    offset = 0;
    phase = UpdatePhase.ready;
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
