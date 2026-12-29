import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/audio_track.dart';
import 'app_directories.dart';

/// 声音书签 / 拾遗胶囊（v1.17）。
///
/// 在一条音轨的某个时间点打点，附一句话备注；播放页顶部摊开「胶囊」，
/// 点一下跳到该位置接着听。纯本地 JSON 存储，不随账号上传。
class SoundBookmark {
  const SoundBookmark({
    required this.id,
    required this.trackId,
    required this.trackTitle,
    required this.positionMs,
    this.note = '',
    required this.createdAt,
  });

  final String id;
  final String trackId;
  final String trackTitle;
  final int positionMs;
  final String note;
  final DateTime createdAt;

  Duration get position => Duration(milliseconds: positionMs);

  Map<String, dynamic> toJson() => {
    'id': id,
    'trackId': trackId,
    'trackTitle': trackTitle,
    'positionMs': positionMs,
    'note': note,
    'createdAt': createdAt.toIso8601String(),
  };

  static SoundBookmark? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final trackId = raw['trackId'];
    final pos = raw['positionMs'];
    if (id is! String || trackId is! String || pos is! int || pos < 0) {
      return null;
    }
    final created = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    return SoundBookmark(
      id: id,
      trackId: trackId,
      trackTitle: raw['trackTitle']?.toString() ?? '',
      positionMs: pos,
      note: raw['note']?.toString() ?? '',
      createdAt: created ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class BookmarkStore extends ChangeNotifier {
  BookmarkStore({Future<Directory> Function()? directoryProvider})
    : _dirProvider = directoryProvider ?? AppDirectories.dataDirectory;

  static const String fileName = 'sound_bookmarks.json';
  static const int maxBookmarks = 500;
  static const int maxNoteLength = 80;

  static final BookmarkStore instance = BookmarkStore();

  final Future<Directory> Function() _dirProvider;
  List<SoundBookmark> _items = const [];
  List<SoundBookmark> get all => _items;
  bool _loaded = false;
  bool get loaded => _loaded;
  Future<void>? _loading;

  Future<File> _file() async {
    final dir = await _dirProvider();
    return File('${dir.path}/$fileName');
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          _items = List.unmodifiable([
            for (final raw in decoded)
              if (SoundBookmark.fromJson(raw) != null) SoundBookmark.fromJson(raw)!,
          ]);
        }
      }
    } catch (e) {
      debugPrint('[Bookmark] 读取失败：$e');
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode([for (final b in _items) b.toJson()]),
        flush: true,
      );
    } catch (e) {
      debugPrint('[Bookmark] 保存失败：$e');
    }
  }

  Future<SoundBookmark?> add(
    AudioTrack track,
    Duration position, {
    String note = '',
  }) async {
    await ensureLoaded();
    if (_items.length >= maxBookmarks) return null;
    final trimmed = note.trim();
    final cleanNote = trimmed.length > maxNoteLength
        ? trimmed.substring(0, maxNoteLength)
        : trimmed;
    final ms = position.inMilliseconds < 0 ? 0 : position.inMilliseconds;
    final now = DateTime.now();
    final bookmark = SoundBookmark(
      id: 'bm_${now.microsecondsSinceEpoch}',
      trackId: track.id,
      trackTitle: track.title,
      positionMs: ms,
      note: cleanNote,
      createdAt: now,
    );
    _items = List.unmodifiable([..._items, bookmark]);
    notifyListeners();
    await _persist();
    return bookmark;
  }

  Future<bool> remove(String id) async {
    await ensureLoaded();
    final next = _items.where((b) => b.id != id).toList();
    if (next.length == _items.length) return false;
    _items = List.unmodifiable(next);
    notifyListeners();
    await _persist();
    return true;
  }

  List<SoundBookmark> forTrack(String trackId) =>
      _items.where((b) => b.trackId == trackId).toList()
        ..sort((a, b) => a.positionMs.compareTo(b.positionMs));

  Future<void> clear() async {
    await ensureLoaded();
    _items = const [];
    notifyListeners();
    await _persist();
  }
}
