import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_directories.dart';

/// 一次清理的结果。
class CachePruneResult {
  const CachePruneResult({
    required this.removedFiles,
    required this.freedBytes,
    required this.remainingBytes,
  });

  final int removedFiles;
  final int freedBytes;
  final int remainingBytes;
}

/// 封面缓存容量/保留期设置（v1.16）。
///
/// 只管理应用自己落盘的「网络封面缓存」目录（covers/network）：
/// 超过保留天数的先删，仍超容量上限再从最旧的删到不超。0 = 不限制。
class CachePolicyStore extends ChangeNotifier {
  static const _maxMbKey = 'cache_cover_max_mb';
  static const _retentionKey = 'cache_cover_retention_days';

  /// 容量档位（MB）；0 表示不限。
  static const List<int> maxMbChoices = [50, 100, 200, 500, 0];

  /// 保留期档位（天）；0 表示永久。
  static const List<int> retentionChoices = [7, 30, 90, 0];

  static final CachePolicyStore instance = CachePolicyStore._();

  int _maxMb = 200;
  int _retentionDays = 30;
  bool _changedLocally = false;
  late final Future<void> _ready = _load();

  CachePolicyStore._();

  int get maxMb => _maxMb;
  int get retentionDays => _retentionDays;
  Future<void> get ready => _ready;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_changedLocally) return;
      _maxMb = prefs.getInt(_maxMbKey) ?? 200;
      _retentionDays = prefs.getInt(_retentionKey) ?? 30;
      notifyListeners();
    } catch (e) {
      debugPrint('[CachePolicy] 读取失败：$e');
    }
  }

  Future<void> setMaxMb(int value) async {
    _changedLocally = true;
    _maxMb = value;
    notifyListeners();
    (await SharedPreferences.getInstance()).setInt(_maxMbKey, value);
  }

  Future<void> setRetentionDays(int value) async {
    _changedLocally = true;
    _retentionDays = value;
    notifyListeners();
    (await SharedPreferences.getInstance()).setInt(_retentionKey, value);
  }

  /// 按当前策略清理网络封面缓存。
  Future<CachePruneResult> pruneNow() =>
      pruneCoverCache(maxMb: _maxMb, retentionDays: _retentionDays);

  static Future<Directory> coverCacheDir() async {
    final data = await AppDirectories.dataDirectory();
    return Directory(p.join(data.path, 'covers', 'network'));
  }

  /// 纯静态清理入口（测试可传入目录）。
  static Future<CachePruneResult> pruneCoverCache({
    required int maxMb,
    required int retentionDays,
    Directory? directory,
  }) async {
    final dir = directory ?? await coverCacheDir();
    if (!await dir.exists()) {
      return const CachePruneResult(
        removedFiles: 0,
        freedBytes: 0,
        remainingBytes: 0,
      );
    }
    final entries = <({File file, DateTime mtime, int size})>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      try {
        final stat = await e.stat();
        entries.add((file: e, mtime: stat.modified, size: stat.size));
      } catch (_) {}
    }
    entries.sort((a, b) => a.mtime.compareTo(b.mtime));
    final now = DateTime.now();
    var removed = 0;
    var freed = 0;
    var total = entries.fold<int>(0, (sum, e) => sum + e.size);

    Future<void> remove(({File file, DateTime mtime, int size}) e) async {
      try {
        await e.file.delete();
        removed++;
        freed += e.size;
        total -= e.size;
      } catch (_) {}
    }

    final kept = <({File file, DateTime mtime, int size})>[];
    for (final e in entries) {
      final expired = retentionDays > 0 &&
          now.difference(e.mtime).inDays >= retentionDays;
      if (expired) {
        await remove(e);
      } else {
        kept.add(e);
      }
    }
    if (maxMb > 0) {
      final limit = maxMb * 1024 * 1024;
      for (final e in kept) {
        if (total <= limit) break;
        await remove(e);
      }
    }
    return CachePruneResult(
      removedFiles: removed,
      freedBytes: freed,
      remainingBytes: total < 0 ? 0 : total,
    );
  }
}
