import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:direct_read_rust/direct_read_rust.dart';

/// 各入口都校验原文件全部字节。通用读取保留原先的异步行为。
Future<String> sourceFileDigest(String path) => ProcessingFeatures.nativeHash
    ? nativeFileDigest(path)
    : _streamDigest(path);

Future<String> _streamDigest(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();

/// 仅用于导入后台任务，复用一块缓冲区读完原件。
Future<String> importFileDigest(String path) async {
  if (!ProcessingFeatures.nativeHash) return _streamDigest(path);
  return nativeBufferedFileDigest(path);
}

/// 独立读取原件，不能占用 PDF 分批整理页面时使用的计算队列。
Future<String> parallelImportDigest(String path) =>
    ProcessingFeatures.nativeHash
    ? Isolate.run(() => nativeBufferedFileDigest(path))
    : Isolate.run(() => _streamDigest(path));
