import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/di/app_providers.dart' show cacheRootPathProvider;
import '../../core/concurrency/background_compute.dart';
import '../../platform/channels/windows_offline_dictionary.dart';
import 'dictionary_library.dart';
import '../../core/diagnostics/app_errors.dart';
import 'mdict_article.dart';

const offlineDictionaryIncluded = bool.fromEnvironment(
  'GT_INCLUDE_OFFLINE_DICTIONARY',
  defaultValue: true,
);
const traceDictionaryLookup = bool.fromEnvironment('GT_TRACE_DICTIONARY');
const _channel = MethodChannel('gtreader/offline_dictionary');

class DictionaryEntry {
  const DictionaryEntry({
    required this.word,
    required this.language,
    required this.partOfSpeech,
    required this.sounds,
    required this.glosses,
    this.sourceWord,
    this.sourceId = 'wiktionary',
    this.customLabel,
    this.article,
  });

  factory DictionaryEntry._decode(String value) {
    final data = jsonDecode(value) as Map<String, Object?>;
    return DictionaryEntry(
      word: data['word']! as String,
      language: data['language']! as String,
      partOfSpeech: data['pos']! as String,
      sounds: (data['sounds']! as List<Object?>).cast<String>(),
      glosses: (data['glosses']! as List<Object?>).cast<String>(),
      sourceWord: data['source_word'] as String?,
      sourceId: data['source'] as String? ?? 'wiktionary',
    );
  }

  final String word;
  final String language;
  final String partOfSpeech;
  final List<String> sounds;
  final List<String> glosses;
  final String? sourceWord;
  final String sourceId;
  final String? customLabel;
  final MdictArticle? article;

  String get groupId => switch (sourceId) {
    'wiktionary' => '$language-wiktionary',
    'cow_linked' || 'cow_synonyms' => 'cow',
    _ => sourceId,
  };
  String get sourceLabel =>
      customLabel ??
      builtinDictionaries.firstWhere((d) => d.id == groupId).name;
}

class NoDictionaryEnabled implements Exception {}

final _han = RegExp(
  r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u{20000}-\u{33fff}]',
  unicode: true,
);
final _loadedFonts = <String, Future<void>>{};

typedef DictionaryLookup = Future<List<DictionaryEntry>> Function(String term);

final offlineDictionaryProvider = Provider<DictionaryLookup>((ref) {
  final bundled = ref.watch(_bundledLookupProvider);
  return (term) async {
    final library = ref.read(dictionaryLibraryProvider);
    final release = await library.gate.enter();
    final unlock = await library.gate.enterBook('dictionary-library');
    try {
      final language = _han.hasMatch(term) ? 'zh' : 'en';
      final sources = await ref.read(dictionarySourcesProvider.future);
      final enabled = sources.where((s) => s.enabled).toList();
      final selected = enabled.where((s) => s.language == language);
      if (selected.isEmpty) throw NoDictionaryEnabled();
      final builtins = enabled.where((s) => s.directory == null);
      // Mixed-script headwords such as DVD can also exist in the Chinese sources.
      final result = <DictionaryEntry>[];
      for (final source in selected.where((s) => s.directory != null)) {
        try {
          final rows = await backgroundCompute(readMdictArticles, (
            source: source,
            term: term,
          ));
          for (final row in rows) {
            await row.article.prepareImages();
            for (final font in row.article.fonts.entries) {
              try {
                await (_loadedFonts[font.key] ??=
                    (FontLoader(font.key)..addFont(
                          Future.value(ByteData.sublistView(font.value)),
                        ))
                        .load());
              } on Exception {
                _loadedFonts.remove(font.key);
              }
            }
            result.add(
              DictionaryEntry(
                word: row.word,
                language: language,
                partOfSpeech: '',
                sounds: const [],
                glosses: const [],
                sourceId: source.id,
                customLabel: source.name,
                article: row.article,
              ),
            );
          }
        } on Exception catch (error, stack) {
          AppErrors.report(error, stack, operation: '读取导入词典失败', notify: false);
          result.add(
            DictionaryEntry(
              word: term,
              language: language,
              partOfSpeech: '',
              sounds: const [],
              glosses: const ['此词典暂时无法读取'],
              sourceId: source.id,
              customLabel: source.name,
            ),
          );
        }
      }
      if (selected.any((s) => s.directory == null)) {
        try {
          final records = await bundled(term);
          for (final source in builtins) {
            result.addAll(records.where((r) => r.groupId == source.id));
          }
        } on Exception catch (error, stack) {
          if (result.isEmpty) rethrow;
          AppErrors.report(error, stack, operation: '读取内置词典失败', notify: false);
          result.add(
            DictionaryEntry(
              word: term,
              language: language,
              partOfSpeech: '',
              sounds: const [],
              glosses: const ['内置词库暂时无法读取'],
              sourceId: 'bundled-error',
              customLabel: '内置词典',
            ),
          );
        }
      }

      return result;
    } finally {
      unlock();
      release();
    }
  };
});

final _bundledLookupProvider = Provider<DictionaryLookup>((ref) {
  if (!Platform.isWindows) return _lookup;
  final cache = p.join(ref.watch(cacheRootPathProvider), 'dictionary');
  final assets = p.join(
    p.dirname(Platform.resolvedExecutable),
    'data',
    'flutter_assets',
    'assets',
    'dictionary',
  );
  final worker = BackgroundExecutor('windows-dictionary');
  ref.onDispose(worker.close);
  return (term) async {
    final records = await worker.run(lookupWindowsDictionary, (
      term: term,
      assets: assets,
      cache: cache,
    ));
    return records.map(DictionaryEntry._decode).toList();
  };
});

Future<List<DictionaryEntry>> _lookup(String term) async {
  final records = await _channel.invokeListMethod<String>('lookup', {
    'term': term,
    if (traceDictionaryLookup) 'trace': true,
  });
  return [
    for (final record in records ?? const <String>[])
      DictionaryEntry._decode(record),
  ];
}
