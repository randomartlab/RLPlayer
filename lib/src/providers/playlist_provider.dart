import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/audio_track.dart';
import '../models/work.dart';
import '../services/local_library_database.dart';
import 'audio_provider.dart';
import 'library_provider.dart';
import '../utils/playback_helpers.dart';

/// 播放列表条目（展示模型）。
class PlaylistItem {
  const PlaylistItem({
    required this.id,
    required this.playlistId,
    this.workId,
    this.nodeId,
    required this.trackKey,
    required this.trackTitle,
    this.workTitle,
    this.coverPath,
    this.available = true,
    this.durationSeconds,
  });

  final int id;
  final int playlistId;
  final int? workId;
  final int? nodeId;
  final String trackKey;
  final String trackTitle;
  final String? workTitle;
  final String? coverPath;

  /// 关联的作品、节点与音频文件当前是否都还在。
  final bool available;

  final int? durationSeconds;
}

/// 播放列表（展示模型）。
class PlaylistInfo {
  const PlaylistInfo({
    required this.id,
    required this.name,
    this.description,
    required this.itemCount,
  });

  final int id;
  final String name;
  final String? description;
  final int itemCount;
}

/// 播放列表提供者（M7，PRD §5.8）。
class PlaylistProvider extends ChangeNotifier {
  PlaylistProvider({
    required this.library,
    this.audio,
    this.playQueue,
  });

  final LibraryProvider library;
  final AudioPlayerProvider? audio;

  /// 测试可注入的入队实现；生产走 [audio.playTracks]。
  final Future<void> Function(List<AudioTrack> tracks, int initialIndex)?
  playQueue;

  List<PlaylistInfo> _playlists = const [];
  List<PlaylistInfo> get playlists => List.unmodifiable(_playlists);

  LocalLibraryDatabase? get _db => library.database;

  Future<void> refresh() async {
    final db = _db;
    if (db == null) return;
    final rows = await db.queryPlaylists();
    _playlists = rows
        .map(
          (r) => PlaylistInfo(
            id: r['id'] as int,
            name: r['name'] as String,
            description: r['description'] as String?,
            itemCount: (r['item_count'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList();
    notifyListeners();
  }

  /// 名称校验：空名、重名（去空白、忽略大小写）返回原因文本，合法返回 null。
  String? nameError(String name, {int? excludeId}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '名称不能为空';
    final lower = trimmed.toLowerCase();
    final duplicate = _playlists.any(
      (p) => p.id != excludeId && p.name.trim().toLowerCase() == lower,
    );
    return duplicate ? '已有同名播放列表' : null;
  }

  /// 新建；空名、重名或数据库不可用时返回 null，调用方按返回值取新列表。
  Future<PlaylistInfo?> create(String name, {String? description}) async {
    final db = _db;
    if (db == null) return null;
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) return null;
    final lower = trimmedName.toLowerCase();
    final clash = _playlists.any(
      (p) => p.name.trim().toLowerCase() == lower,
    );
    if (clash) return null;
    final trimmedDesc = description?.trim();
    final id = await db.insertPlaylist(
      trimmedName.length > 50 ? trimmedName.substring(0, 50) : trimmedName,
      description: trimmedDesc == null || trimmedDesc.isEmpty
          ? null
          : trimmedDesc.substring(
              0,
              trimmedDesc.length > 200 ? 200 : trimmedDesc.length,
            ),
    );
    await refresh();
    for (final p in _playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> remove(int playlistId) async {
    await _db?.deletePlaylist(playlistId);
    await refresh();
  }

  /// 重命名；校验空名与重名，成功返回 true。
  Future<bool> rename(int playlistId, String name) async {
    final db = _db;
    if (db == null) return false;
    if (nameError(name, excludeId: playlistId) != null) return false;
    final ok = await db.renamePlaylist(playlistId, name);
    await refresh();
    return ok;
  }

  Future<List<PlaylistItem>> itemsOf(int playlistId) async {
    final db = _db;
    if (db == null) return const [];
    final rows = await db.queryPlaylistItems(playlistId);
    final items = <PlaylistItem>[];
    for (final r in rows) {
      final linked = ((r['linked'] as num?)?.toInt() ?? 0) == 1;
      final filePath = r['file_path'] as String?;
      final exists = linked &&
          filePath != null &&
          filePath.isNotEmpty &&
          File(filePath).existsSync();
      items.add(
        PlaylistItem(
          id: r['id'] as int,
          playlistId: r['playlist_id'] as int,
          workId: r['work_id'] as int?,
          nodeId: r['node_id'] as int?,
          trackKey: r['track_key'] as String,
          trackTitle: r['track_title'] as String,
          workTitle: r['work_title'] as String?,
          coverPath: r['cover_path'] as String?,
          available: exists,
          durationSeconds: (r['duration_seconds'] as num?)?.toInt(),
        ),
      );
    }
    return items;
  }

  /// 加入音轨（本地作品音轨节点）。返回 true 表示这次是新加入的，
  /// false 表示原本就在列表里（不重复插入）。
  Future<bool> addTrack(int playlistId, Work work, FileNode node) async {
    final db = _db;
    if (db == null) return false;
    final added = await db.addPlaylistItem(playlistId, {
      'work_id': work.id,
      'node_id': node.id,
      'track_key': 'node_${node.id}',
      'track_title': node.displayName,
      'work_title': work.title,
      'cover_path': work.coverPath,
    });
    await refresh();
    return added;
  }

  /// 该曲已在哪些播放列表里（添加面板标注“已加入”用）。
  Future<Set<int>> playlistIdsForTrack(String trackKey) async {
    final db = _db;
    if (db == null || trackKey.isEmpty) return const {};
    return db.playlistIdsContaining(trackKey);
  }

  /// 从播放列表移除指定曲目（添加面板里点已加入项用）。
  Future<void> removeTrack(int playlistId, String trackKey) async {
    await _db?.removePlaylistItemByTrack(playlistId, trackKey);
    await refresh();
  }

  Future<void> removeItem(int itemId) async {
    await _db?.removePlaylistItem(itemId);
    await refresh();
  }

  /// 移除并返回被删行（含原 sort_index）供撤销插回。
  Future<Map<String, Object?>?> removeItemForUndo(PlaylistItem item) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.queryPlaylistItems(item.playlistId);
    Map<String, Object?>? snapshot;
    for (final r in rows) {
      if (r['id'] == item.id) {
        snapshot = {
          'id': r['id'],
          'playlist_id': r['playlist_id'],
          'work_id': r['work_id'],
          'node_id': r['node_id'],
          'track_key': r['track_key'],
          'track_title': r['track_title'],
          'work_title': r['work_title'],
          'cover_path': r['cover_path'],
          'sort_index': r['sort_index'],
        };
        break;
      }
    }
    if (snapshot == null) return null;
    await db.removePlaylistItem(item.id);
    await refresh();
    return snapshot;
  }

  Future<void> restoreItem(Map<String, Object?> snapshot) async {
    final db = _db;
    if (db == null) return;
    await db.restorePlaylistItem(snapshot);
    await refresh();
  }

  Future<void> reorder(int playlistId, List<PlaylistItem> ordered) async {
    await _db?.reorderPlaylistItems(
      playlistId,
      ordered.map((i) => i.id).toList(),
    );
  }

  /// 整体播放：每条记录只取它自己那一首音轨（不再扩成整张作品），
  /// 失效条目跳过。[startIndex] 是对 [itemsOf] 结果的条目下标；
  /// 命中失效条目时从它之后第一条可播的开始。返回实际入队曲数。
  Future<int> playAll(int playlistId, {int startIndex = 0}) async {
    final items = await itemsOf(playlistId);
    final queue = <AudioTrack>[];
    final itemToTrack = <int, int>{};
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (!item.available) continue;
      final workId = item.workId;
      final nodeId = item.nodeId;
      if (workId == null || nodeId == null) continue;
      final work = library.works.where((w) => w.id == workId).firstOrNull;
      if (work == null) continue;
      final nodes = await library.nodesOf(work);
      final node = nodes.where((n) => n.id == nodeId).firstOrNull;
      if (node == null) continue;
      final one = tracksOf(work, [node]);
      if (one.isEmpty) continue;
      itemToTrack[i] = queue.length;
      queue.addAll(one);
    }
    if (queue.isEmpty) return 0;
    final start = itemToTrack.keys.where((i) => i >= startIndex).firstOrNull;
    final index = start == null ? 0 : itemToTrack[start]!;
    final play = playQueue;
    if (play != null) {
      await play(queue, index);
    } else {
      await audio?.playTracks(queue, initialIndex: index);
    }
    return queue.length;
  }
}
