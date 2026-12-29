import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_directories.dart';

/// 本地收听统计（v1.17）：按日、按「星期 × 小时」累计听音时长。
///
/// 只写应用数据目录的 `listening_stats.json`，不上传、不含曲目内容。
class ListeningStatsData {
  ListeningStatsData({
    Map<String, int>? dailyMs,
    Map<String, List<int>>? heatMs,
    Set<String>? trackIds,
  }) : dailyMs = dailyMs ?? {},
       heatMs = heatMs ?? {},
       trackIds = trackIds ?? {};

  /// 'yyyy-MM-dd' → 该日总听音毫秒。
  final Map<String, int> dailyMs;

  /// 'yyyy-MM-dd' → 24 个小时桶的毫秒。
  final Map<String, List<int>> heatMs;
  final Set<String> trackIds;

  Map<String, dynamic> toJson() => {
    'dailyMs': dailyMs,
    'heatMs': heatMs,
    'trackIds': trackIds.toList(),
  };

  static ListeningStatsData fromJson(dynamic raw) {
    final data = ListeningStatsData();
    if (raw is! Map) return data;
    final daily = raw['dailyMs'];
    if (daily is Map) {
      daily.forEach((k, v) {
        if (k is String && v is int && v >= 0) data.dailyMs[k] = v;
      });
    }
    final heat = raw['heatMs'];
    if (heat is Map) {
      heat.forEach((k, v) {
        if (k is String && v is List) {
          final buckets = List<int>.filled(24, 0);
          for (var i = 0; i < 24 && i < v.length; i++) {
            final n = v[i];
            if (n is int && n >= 0) buckets[i] = n;
          }
          data.heatMs[k] = buckets;
        }
      });
    }
    final ids = raw['trackIds'];
    if (ids is List) {
      for (final id in ids) {
        if (id is String) data.trackIds.add(id);
      }
    }
    return data;
  }

  /// 7×24 热力：行 = 周一..周日（1..7），列 = 0..23 点。
  List<List<int>> weekdayHourHeat() {
    final heat = List.generate(7, (_) => List<int>.filled(24, 0));
    final re = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
    heatMs.forEach((day, buckets) {
      final m = re.firstMatch(day);
      if (m == null) return;
      final date = DateTime(
        int.parse(m.group(1)!),
        int.parse(m.group(2)!),
        int.parse(m.group(3)!),
      );
      final row = date.weekday - 1;
      for (var h = 0; h < 24 && h < buckets.length; h++) {
        heat[row][h] += buckets[h];
      }
    });
    return heat;
  }

  int totalMs() => dailyMs.values.fold<int>(0, (a, b) => a + b);

  /// 截止某天的连续收听天数（当天没听则从昨天往前数）。
  int streakDays(DateTime today, {int minMsPerDay = 60 * 1000}) {
    var cursor = DateTime(today.year, today.month, today.day);
    if ((dailyMs[dateKey(cursor)] ?? 0) < minMsPerDay) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    var streak = 0;
    while ((dailyMs[dateKey(cursor)] ?? 0) >= minMsPerDay) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return streak;
  }

  static String dateKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

class ListeningStatsStore extends ChangeNotifier {
  ListeningStatsStore({Future<Directory> Function()? directoryProvider})
    : _dirProvider = directoryProvider ?? AppDirectories.dataDirectory;

  static const String fileName = 'listening_stats.json';
  static final ListeningStatsStore instance = ListeningStatsStore();

  final Future<Directory> Function() _dirProvider;
  ListeningStatsData _data = ListeningStatsData();
  ListeningStatsData get data => _data;

  bool _loaded = false;
  Future<void>? _loading;
  bool _dirty = false;
  Timer? _saveTimer;

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        _data = ListeningStatsData.fromJson(
          jsonDecode(await file.readAsString()),
        );
      }
    } catch (e) {
      debugPrint('[Stats] 读取失败：$e');
    }
    _loaded = true;
    notifyListeners();
  }

  Future<File> _file() async {
    final dir = await _dirProvider();
    return File('${dir.path}/$fileName');
  }

  /// 记一段听音；ms 非法或为 0 时忽略。
  void record(String trackId, int ms, {DateTime? at}) {
    if (ms <= 0) return;
    if (_loaded) _apply(trackId, ms, at ?? DateTime.now());
  }

  /// 已加载后调用；未加载时先入内存再落盘（避免 await 丢时长）。
  void recordNow(String trackId, int ms, {DateTime? at}) {
    if (ms <= 0) return;
    _apply(trackId, ms, at ?? DateTime.now());
  }

  void _apply(String trackId, int ms, DateTime when) {
    final day = ListeningStatsData.dateKey(when);
    _data.dailyMs[day] = (_data.dailyMs[day] ?? 0) + ms;
    final buckets = _data.heatMs.putIfAbsent(day, () => List<int>.filled(24, 0));
    buckets[when.hour] += ms;
    if (trackId.isNotEmpty) _data.trackIds.add(trackId);
    _dirty = true;
    notifyListeners();
    _saveTimer ??= Timer(const Duration(seconds: 15), () {
      _saveTimer = null;
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(_data.toJson()), flush: true);
    } catch (e) {
      _dirty = true;
      debugPrint('[Stats] 保存失败：$e');
    }
  }

  Future<void> clear() async {
    _data = ListeningStatsData();
    _dirty = true;
    notifyListeners();
    await flush();
  }

  @visibleForTesting
  void resetForTest() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _data = ListeningStatsData();
    _dirty = false;
    _loaded = false;
    _loading = null;
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }
}
