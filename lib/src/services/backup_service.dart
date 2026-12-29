import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_directories.dart';

/// 单机备份 `.rlplayer` 的导出/导入结果。
class BackupResult {
  const BackupResult({
    required this.path,
    required this.entryCount,
    this.removedBeforeWrite = 0,
  });

  final String path;
  final int entryCount;

  /// 兼容旧调用：本次未删除任何内容。
  final int removedBeforeWrite;
}

class BackupException implements Exception {
  const BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// RLPlayer 单机备份（v1.16，对齐 Neiro `.neiro` 全量备份但只导本机）
///
/// 文件格式：`RLPB1`(5 字节魔数) + SHA-256(原始 JSON UTF-8 的 32 字节摘要)
/// + gzip(UTF-8 JSON)。JSON：`{format, version:1, exportedAt, prefs:{key: typedValue}}`。
/// 凭据类键（token/secret/password/cookie/credential/auth）一律不导出、不导入。
class BackupService {
  static const String magic = 'RLPB1';
  static const int version = 1;

  static final RegExp _sensitive = RegExp(
    r'token|secret|password|cookie|credential|auth',
    caseSensitive: false,
  );

  static bool isSensitiveKey(String key) => _sensitive.hasMatch(key);

  /// 备份落盘目录：应用下载根（Android 为外部存储 RLPlayer-downloads）。
  static Future<Directory> backupDirectory() async {
    final root = Directory(await AppDirectories.downloadRoot());
    if (!await root.exists()) await root.create(recursive: true);
    final dir = Directory(p.join(root.path, 'backups'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<List<File>> listBackups() async {
    try {
      final dir = await backupDirectory();
      final files = await dir
          .list()
          .where((e) => e is File && e.path.endsWith('.rlplayer'))
          .cast<File>()
          .toList();
      final withStat = await Future.wait(
        files.map((f) async => (f, await f.lastModified())),
      );
      withStat.sort((a, b) => b.$2.compareTo(a.$2));
      return withStat.map((e) => e.$1).toList();
    } catch (e) {
      debugPrint('[Backup] 列目录失败：$e');
      return const [];
    }
  }

  /// 导出当前 SharedPreferences（剔除凭据）到 `.rlplayer` 文件。
  static Future<BackupResult> exportBackup() async {
    final prefs = await SharedPreferences.getInstance();
    final map = <String, Object>{};
    for (final key in prefs.getKeys()) {
      if (isSensitiveKey(key)) continue;
      final value = prefs.get(key);
      if (value == null) continue;
      map[key] = value;
    }
    final payload = <String, dynamic>{
      'format': 'rlplayer-backup',
      'version': version,
      'exportedAt': DateTime.now().toIso8601String(),
      'prefs': map,
    };
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final digest = sha256.convert(raw).bytes;
    final gz = Uint8List.fromList(gzip.encode(raw));
    final out = BytesBuilder(copy: false)
      ..add(ascii.encode(magic))
      ..add(digest)
      ..add(gz);
    final dir = await backupDirectory();
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final file = File(p.join(dir.path, 'rlplayer-backup-$stamp.rlplayer'));
    await file.writeAsBytes(out.toBytes(), flush: true);
    return BackupResult(path: file.path, entryCount: map.length);
  }

  /// 校验并通过后把备份里的偏好写回本机；返回写入条数。校验失败抛异常，不写任何键。
  static Future<int> importBackup(File file) async {
    if (!await file.exists()) {
      throw const BackupException('备份文件不存在');
    }
    final bytes = await file.readAsBytes();
    final parsed = _decode(bytes);
    final prefs = await SharedPreferences.getInstance();
    final map = parsed['prefs'];
    if (map is! Map) {
      throw const BackupException('备份内容缺少 prefs');
    }
    var written = 0;
    for (final entry in map.entries) {
      final key = entry.key.toString();
      if (isSensitiveKey(key)) continue;
      final value = entry.value;
      final ok = switch (value) {
        bool v => await prefs.setBool(key, v),
        int v => await prefs.setInt(key, v),
        double v => await prefs.setDouble(key, v),
        String v => await prefs.setString(key, v),
        List v => await prefs.setStringList(
          key,
          v.map((e) => e.toString()).toList(),
        ),
        _ => false,
      };
      if (ok) written++;
    }
    return written;
  }

  /// 解析并校验字节（拆出给测试用）。
  @visibleForTesting
  static Map<String, dynamic> decodeBackupBytes(Uint8List bytes) =>
      _decode(bytes);

  static Map<String, dynamic> _decode(Uint8List bytes) {
    final minLen = magic.length + 32 + 2;
    if (bytes.length < minLen) {
      throw const BackupException('不是有效的 .rlplayer 备份（文件过短）');
    }
    final head = ascii.decode(bytes.sublist(0, magic.length), allowInvalid: true);
    if (head != magic) {
      throw const BackupException('不是有效的 .rlplayer 备份（魔数不匹配）');
    }
    final digest = bytes.sublist(magic.length, magic.length + 32);
    final gz = bytes.sublist(magic.length + 32);
    Uint8List raw;
    try {
      raw = Uint8List.fromList(gzip.decode(gz));
    } catch (_) {
      throw const BackupException('备份已损坏（解压失败）');
    }
    final actual = sha256.convert(raw).bytes;
    for (var i = 0; i < 32; i++) {
      if (actual[i] != digest[i]) {
        throw const BackupException('备份校验失败（SHA-256 不匹配，文件可能被改动或截断）');
      }
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(raw));
    } catch (_) {
      throw const BackupException('备份内容不是合法 JSON');
    }
    if (decoded is! Map) {
      throw const BackupException('备份内容格式错误');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['format'] != 'rlplayer-backup') {
      throw const BackupException('认不出这份备份（format 不符）');
    }
    final v = map['version'];
    if (v is! int || v > version) {
      throw BackupException('备份版本 $v 高于本应用支持的 $version，请先升级应用');
    }
    return map;
  }
}
