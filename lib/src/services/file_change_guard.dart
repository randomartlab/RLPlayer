import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// 文件内容指纹：首尾各取 64KB 做 md5（不足 128KB 时整份参与哈希）。
///
/// 全量扫描、库轮询、当前播放文件监视三处共用同一份算法，任何一处改了
/// 采样窗口都会让另外两处的哈希对不上，所以只在这里实现一次。
class FileChangeGuard {
  FileChangeGuard._();

  static const int sampleBytes = 64 * 1024;

  /// 近期替换窗口：文件 mtime 距上次记录不足 10 分钟时，认为它仍可能
  /// 被“原样回写时间戳”的替换工具改过，轻量轮询为此类文件补算哈希。
  static const int recentWindowMs = 10 * 60 * 1000;

  static Future<String> sampleHash(File file, [int? sizeHint]) async {
    final size = sizeHint ?? await file.length();
    final raf = await file.open();
    try {
      final head = await raf.read(size < sampleBytes ? size : sampleBytes);
      if (size <= sampleBytes || size <= head.length) {
        return md5.convert(head).toString();
      }
      final tailStart = size - sampleBytes;
      await raf.setPosition(tailStart);
      final tail = await raf.read(sampleBytes);
      return md5.convert([...head, ...tail]).toString();
    } finally {
      await raf.close();
    }
  }

  static bool statDiffers({
    required int sizeBytes,
    required int mtimeMs,
    required FileStat stat,
  }) {
    return stat.size != sizeBytes ||
        stat.modified.millisecondsSinceEpoch != mtimeMs;
  }

  static bool withinRecentWindow(int mtimeMs, {DateTime? now}) {
    final diff = (now ?? DateTime.now()).millisecondsSinceEpoch - mtimeMs;
    return diff >= 0 && diff < recentWindowMs;
  }

  /// 等 [settle] 后重新 stat，两次一致才返回，否则返回 null（文件仍在被写）。
  static Future<FileStat?> stableStat(
    File file, {
    Duration settle = const Duration(milliseconds: 300),
  }) async {
    try {
      final first = await file.stat();
      if (first.type == FileSystemEntityType.notFound) return null;
      await Future<void>.delayed(settle);
      final second = await file.stat();
      if (second.type == FileSystemEntityType.notFound) return null;
      if (second.size != first.size ||
          second.modified.millisecondsSinceEpoch !=
              first.modified.millisecondsSinceEpoch) {
        return null;
      }
      return second;
    } on FileSystemException {
      return null;
    }
  }

  /// 抽样哈希是否与已知值不同；读文件失败（正被写入/删除）视为“不确定”，返回 false。
  static Future<bool> hashDiffers(String path, String knownHash) async {
    try {
      final file = File(path);
      final hash = await sampleHash(file);
      return knownHash.isNotEmpty && hash != knownHash;
    } on FileSystemException {
      return false;
    }
  }
}
