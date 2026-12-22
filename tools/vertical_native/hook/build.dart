// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final archive = input.packageRoot.resolve(
    'third_party/harfbuzz-15.0.0-src.zip',
  );
  final source = input.outputDirectory.resolve('harfbuzz-15.0.0/');
  for (final item in ZipDecoder().decodeBytes(
    await File.fromUri(archive).readAsBytes(),
    verify: true,
  )) {
    if (!item.isFile) continue;
    final uri = source.resolve(item.name.replaceAll('\\', '/'));
    if (!uri.path.startsWith(source.path)) throw FormatException(item.name);
    final file = File.fromUri(uri);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(item.content);
  }
  output.dependencies.add(archive);
  final windows = input.config.code.targetOS == OS.windows;
  final compiled = BuildOutputBuilder();
  await CBuilder.library(
    name: 'taletin_vertical',
    assetName: 'vertical_native',
    sources: ['src/vertical.cpp', source.resolve('harfbuzz.cc').toFilePath()],
    includes: [source.toFilePath()],
    language: Language.cpp,
    cppLinkStdLib: windows ? null : 'c++_static',
    libraries: windows ? const [] : const ['m'],
    std: 'c++17',
    defines: {
      'HB_NO_VISIBILITY': null,
      // Windows 由 HarfBuzz 自动选择文件映射。Android 也只读用到的系统字库页。
      if (input.config.code.targetOS == OS.android) ...{
        'HAVE_MMAP': '1',
        'HAVE_SYS_MMAN_H': '1',
        'HAVE_UNISTD_H': '1',
      },
    },
    flags: windows
        ? ['/bigobj', '/utf-8', '/EHsc']
        : ['-Wl,-z,max-page-size=16384', '-Wl,--no-undefined'],
  ).run(input: input, output: compiled);
  final result = compiled.build();
  for (final asset in result.assets.code) {
    output.assets.code.add(asset);
  }
  // HarfBuzz 解包后的文件由此 hook 生成，输入以源码压缩包为准。
  output.dependencies.addAll(
    result.dependencies.where((uri) => !uri.path.startsWith(source.path)),
  );
});
