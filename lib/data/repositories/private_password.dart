import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../database/app_database.dart';

const privatePasswordKey = 'privatePassword';

Future<String> _derive(String digits, String salt) async {
  final key =
      await Argon2id(
        memory: 19456,
        iterations: 2,
        parallelism: 1,
        hashLength: 32,
      ).deriveKey(
        secretKey: SecretKey(utf8.encode(digits)),
        nonce: base64Decode(salt),
      );
  return base64Encode(await key.extractBytes());
}

Future<String> _hash(String digits, String salt) =>
    Isolate.run(() => _derive(digits, salt));

/// 密码记录跟随书库备份。设备标记仅放在书库目录之外，换机后先核对原密码。
class PrivatePassword {
  PrivatePassword(this.db, String libraryPath, {this.hash = _hash})
    : marker = File(p.join(p.dirname(libraryPath), 'private-device'));
  final AppDatabase db;
  final File marker;
  final Future<String> Function(String, String) hash;

  Future<Map<String, dynamic>?> read() async {
    final row =
        await (db.select(db.preferences)..where(
              (p) =>
                  p.scope.equals('global') &
                  p.scopeId.equals('global') &
                  p.key.equals(privatePasswordKey),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    final data = jsonDecode(row.valueJson) as Map<String, dynamic>;
    if (data['algorithm'] != 'argon2id-v1' ||
        data['salt'] is! String ||
        data['hash'] is! String) {
      throw const FormatException('无法读取隐私分组密码');
    }
    return data;
  }

  Future<void> _write(Map<String, dynamic> value) => db
      .into(db.preferences)
      .insertOnConflictUpdate(
        PreferencesCompanion.insert(
          scope: 'global',
          scopeId: 'global',
          key: privatePasswordKey,
          valueJson: jsonEncode(value),
          updatedAt: DateTime.now().toUtc(),
        ),
      );

  Future<bool> trusted(String salt) async {
    try {
      return await marker.readAsString() == salt;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> bind(String salt) async {
    try {
      await marker.writeAsString(salt, flush: true);
    } on FileSystemException {
      /* 设备标记写入失败仍可使用分组密码。 */
    }
  }

  Future<bool> set(
    String digits, {
    required String? previousSalt,
    required bool Function() current,
  }) async {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(digits)) {
      throw const FormatException('请输入六位数字');
    }
    final random = Random.secure();
    final salt = base64Encode(List.generate(16, (_) => random.nextInt(256)));
    final digest = await hash(digits, salt);
    if (!current()) return false;
    final saved = await db.transaction(() async {
      if ((await read())?['salt'] != previousSalt || !current()) return false;
      await _write({
        'algorithm': 'argon2id-v1',
        'memoryKiB': 19456,
        'iterations': 2,
        'parallelism': 1,
        'salt': salt,
        'hash': digest,
      });
      return true;
    });
    if (saved) await bind(salt);
    return saved;
  }

  int remaining(Map<String, dynamic> data) => max(
    0,
    (((data['until'] as int? ?? 0) - DateTime.now().millisecondsSinceEpoch) /
            1000)
        .ceil(),
  );

  Future<bool> verify(
    String digits,
    Map<String, dynamic> data,
    bool Function() current,
  ) async {
    if (remaining(data) > 0) return false;
    final salt = data['salt'] as String;
    final correct = await hash(digits, salt) == data['hash'];
    if (!current()) return false;
    final verified = await db.transaction(() async {
      final latest = await read();
      if (latest == null ||
          latest['salt'] != salt ||
          remaining(latest) > 0 ||
          !current()) {
        return false;
      }
      final attempts = correct ? 0 : (latest['attempts'] as int? ?? 0) + 1;
      final wait = attempts < 5 ? 0 : min(300, 5 << min(6, attempts - 5));
      latest['attempts'] = attempts;
      latest['until'] = DateTime.now().millisecondsSinceEpoch + wait * 1000;
      await _write(latest);
      data.addAll(latest);
      return correct;
    });
    if (verified) await bind(salt);
    return verified;
  }
}
