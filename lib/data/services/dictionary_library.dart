import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:direct_read_rust/mdict.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/di/app_providers.dart';
import '../../core/concurrency/background_compute.dart';
import '../../domain/services/library_file_gate.dart';

class DictionarySource {
  const DictionarySource(
    this.id,
    this.language,
    this.name, {
    this.directory,
    this.enabled = true,
  });
  final String id, language, name;
  final String? directory;
  final bool enabled;
  String get mdx => p.join(directory!, 'dictionary.mdx');
}

const builtinDictionaries = [
  DictionarySource('zh-wiktionary', 'zh', '维基词典'),
  DictionarySource('cow', 'zh', '汉语开放词网'),
  DictionarySource('cedict', 'zh', 'CC-CEDICT'),
  DictionarySource('en-wiktionary', 'en', '维基词典'),
  DictionarySource('ecdict', 'en', 'ECDICT（基础版）'),
];

final dictionaryLibraryProvider = Provider(
  (ref) => DictionaryLibrary(
    Directory(p.join(ref.watch(libraryRootPathProvider), 'dictionaries')),
    ref.watch(libraryFileGateProvider),
  ),
);
final dictionarySourcesProvider = FutureProvider(
  (ref) => ref.watch(dictionaryLibraryProvider).sources(),
);

class DictionaryLibrary {
  DictionaryLibrary(this.root, this.gate);
  final Directory root;
  final LibraryFileGate gate;
  File get _catalog => File(p.join(root.path, 'sources.json'));

  Future<Map<String, dynamic>> _read() async => await _catalog.exists()
      ? jsonDecode(await _catalog.readAsString()) as Map<String, dynamic>
      : {};

  Future<List<DictionarySource>> sources() async {
    final data = await _read();
    final disabled = Set.of(data['disabled'] as List? ?? []);
    return [
      for (final row in (data['imports'] as List? ?? []))
        if (_validId(row['id']))
          DictionarySource(
            row['id'],
            row['language'],
            row['name'],
            directory: p.join(root.path, row['id']),
            enabled: !disabled.contains(row['id']),
          ),
      for (final source in builtinDictionaries)
        DictionarySource(
          source.id,
          source.language,
          source.name,
          enabled: !disabled.contains(source.id),
        ),
    ];
  }

  static bool _validId(dynamic value) =>
      value is String && RegExp(r'^(zh|en)-[a-f0-9]{64}$').hasMatch(value);

  Future<T> _edit<T>(Future<T> Function(Map<String, dynamic>) action) async {
    final release = await gate.enter();
    final unlock = await gate.enterBook('dictionary-library');
    try {
      await root.create(recursive: true);
      final data = await _read();
      return await action(data);
    } finally {
      unlock();
      release();
    }
  }

  Future<void> _save(Map<String, dynamic> data) async {
    final part = File('${_catalog.path}.part');
    await part.writeAsString(jsonEncode(data), flush: true);
    await part.rename(_catalog.path);
  }

  Future<void> toggle(String id, bool enabled) => _edit((data) async {
    final disabled = Set.of(data['disabled'] as List? ?? []);
    if (enabled) {
      disabled.remove(id);
    } else {
      disabled.add(id);
    }
    data['disabled'] = disabled.toList();
    await _save(data);
  });

  Future<void> rename(String id, String name) => _edit((data) async {
    final value = name.trim();
    if (value.isEmpty) throw const FormatException('请输入词典名称');
    final rows = data['imports'] as List;
    rows.firstWhere((row) => row['id'] == id)['name'] = value;
    await _save(data);
  });

  Future<void> remove(String id) => _edit((data) async {
    if (!_validId(id)) throw const FormatException('请选择导入的词典');
    (data['imports'] as List).removeWhere((row) => row['id'] == id);
    (data['disabled'] as List?)?.remove(id);
    await _save(data);
    final dir = Directory(p.join(root.path, id));
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<void> addResources(
    DictionarySource source,
    List<String> files,
  ) => _edit((data) async {
    if (!_validId(source.id) ||
        !(data['imports'] as List).any((row) => row['id'] == source.id)) {
      throw const FormatException('词典已移除');
    }
    final stage = await root.parent.parent.createTemp('.dictionary-resources-');
    try {
      await backgroundCompute(_copyResources, (
        stage: stage.path,
        paths: files,
      ));
      final parent = await Directory(
        p.join(root.path, source.id, 'attachments'),
      ).create(recursive: true);
      await stage.rename(
        p.join(parent.path, DateTime.now().microsecondsSinceEpoch.toString()),
      );
    } finally {
      if (await stage.exists()) await stage.delete(recursive: true);
    }
  });

  Future<void> importFiles(String language, List<String> paths) async {
    final dictionaries = paths
        .where((f) => p.extension(f).toLowerCase() == '.mdx')
        .toList();
    if (dictionaries.isEmpty) throw const FormatException('请选择 MDX 词典文件');
    if (language != 'en' && language != 'zh') {
      throw ArgumentError.value(language);
    }
    // No cross-assignment of an ambiguously named sidecar in a multiple selection.
    final failures = <String>[];
    for (final mdx in dictionaries) {
      try {
        await _edit((data) async {
          final stage = await root.parent.parent.createTemp('.dictionary-');
          try {
            final result = await backgroundCompute(_copyDictionary, (
              mdx: mdx,
              stage: stage.path,
              extra: dictionaries.length == 1 ? paths : <String>[],
            ));
            final id = '$language-${result.hash}';
            final rows = (data['imports'] ??= []) as List;
            if (rows.any((row) => row['id'] == id)) {
              throw FormatException('已导入「${result.name}」');
            }
            final dest = Directory(p.join(root.path, id));
            // A crash before catalog publication can leave only an unreferenced copy.
            if (await dest.exists()) await dest.delete(recursive: true);
            await stage.rename(dest.path);
            rows.insert(0, {
              'id': id,
              'language': language,
              'name': result.name,
            });
            try {
              await _save(data);
            } catch (_) {
              await dest.delete(recursive: true);
              rethrow;
            }
          } finally {
            if (await stage.exists()) await stage.delete(recursive: true);
          }
        });
      } on Exception catch (error) {
        failures.add(
          '${p.basename(mdx)}：${error is FormatException ? error.message : error}',
        );
      }
    }
    if (failures.isNotEmpty) throw FormatException(failures.join('\n'));
  }
}

Future<({String hash, String name})> _copyDictionary(
  ({String mdx, String stage, List<String> extra}) request,
) async {
  final source = File(request.mdx);
  final file = await source.copy(p.join(request.stage, 'dictionary.mdx'));
  // 校验词典并建立索引。展示名称取用户选择的文件名，保留版本号等信息。
  readMdict(file.path, 'info', '', p.join(request.stage, 'keys.index'));
  final stem = p.basenameWithoutExtension(source.path);
  final base = RegExp.escape(stem);
  final matching = RegExp('^$base(?:[.][0-9]+)?[.]mdd\$', caseSensitive: false);
  final extras = <String>{...request.extra};
  await for (final entity in source.parent.list(followLinks: false)) {
    if (entity is File &&
        (matching.hasMatch(p.basename(entity.path)) ||
            p.basename(entity.path).toLowerCase() ==
                '${stem.toLowerCase()}.css')) {
      extras.add(entity.path);
    }
  }
  await _copyResources((stage: request.stage, paths: extras.toList()));
  return (
    hash: (await sha256.bind(file.openRead()).first).toString(),
    name: stem,
  );
}

Future<void> _copyResources(
  ({String stage, List<String> paths}) request,
) async {
  final resources = Directory(p.join(request.stage, 'resources'));
  for (final path in request.paths) {
    final ext = p.extension(path).toLowerCase();
    if (ext == '.mdx') continue;
    if (ext == '.mdd') {
      final copied = await File(path)
          .copy(p.join(request.stage, p.basename(path)));
      readMdict(copied.path, 'checkMdd');
    } else {
      await resources.create(recursive: true);
      await File(path).copy(p.join(resources.path, p.basename(path)));
    }
  }
}
