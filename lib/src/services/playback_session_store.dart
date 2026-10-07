import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/audio_track.dart';

/// 播放会话快照（队列 + 当前序号 + 进度）。
class PlaybackSnapshot {
  const PlaybackSnapshot({
    required this.queue,
    required this.index,
    required this.positionMs,
    required this.ownerKey,
  });

  final List<AudioTrack> queue;
  final int index;
  final int positionMs;

  /// 会话归属键（当前为音源 host 或 'local'）：换账号/换来源后旧快照自动作废，
  /// 避免把上一次别的实例的队列恢复进来（借鉴 kikoflu ownerKey 设计）。
  final String ownerKey;

  Map<String, dynamic> toJson() => {
        'queue': queue.map((t) => t.toJson()).toList(),
        'index': index,
        'positionMs': positionMs,
        'ownerKey': ownerKey,
      };

  static PlaybackSnapshot? fromJson(Map<String, dynamic> json) {
    try {
      final rawQueue = json['queue'];
      if (rawQueue is! List || rawQueue.isEmpty) return null;
      final queue = rawQueue
          .whereType<Map>()
          .map((m) => AudioTrack.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      if (queue.isEmpty) return null;
      return PlaybackSnapshot(
        queue: queue,
        index: (json['index'] as num?)?.toInt() ?? 0,
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        ownerKey: json['ownerKey'] as String? ?? 'local',
      );
    } catch (e) {
      debugPrint('[Session] 快照解析失败（丢弃）：$e');
      return null;
    }
  }
}

/// 播放会话持久化（SharedPreferences）。
///
/// 修复：ASMR 单册数小时、多文件队列，此前进程被系统杀掉/用户划掉任务后
/// 队列与进度全丢，重开回到「无正在播放」。
///
/// 写入一律串行化（`_chain`）：进度 checkpoint 与状态跃迁可能同帧触发，
/// 并发 write 同一 key 会互相覆盖出半截 JSON。
class PlaybackSessionStore {
  static const String _key = 'playback_session_v1';

  Future<void> _chain = Future<void>.value();

  Future<void> save(PlaybackSnapshot snapshot) {
    _chain = _chain.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_key, jsonEncode(snapshot.toJson()));
      } catch (e) {
        debugPrint('[Session] 落盘失败：$e');
      }
    });
    return _chain;
  }

  Future<PlaybackSnapshot?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return null;
      return PlaybackSnapshot.fromJson(
          jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('[Session] 读取失败：$e');
      return null;
    }
  }

  Future<void> clear() {
    _chain = _chain.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_key);
      } catch (e) {
        debugPrint('[Session] 清除失败：$e');
      }
    });
    return _chain;
  }
}
