import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/work.dart';

/// 屏蔽名单（v1.17）：按作品（RJ 号 / 标题）或作者（社团 / 歌手）隐藏条目。
///
/// 只影响「列表里看得见什么」，不删除任何文件、不阻止直接打开。
class BlocklistStore extends ChangeNotifier {
  static const String _key = 'blocklist_v1';
  static final BlocklistStore instance = BlocklistStore._();

  BlocklistStore._() {
    _ready = _load();
  }

  late final Future<void> _ready;
  Future<void> get ready => _ready;

  final Map<String, String> _works = {}; // key -> 显示名
  final Map<String, String> _authors = {}; // lower(name) -> 原名

  Map<String, String> get blockedWorks => Map.unmodifiable(_works);
  Map<String, String> get blockedAuthors => Map.unmodifiable(_authors);
  bool get isEmpty => _works.isEmpty && _authors.isEmpty;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final works = decoded['works'];
        if (works is Map) {
          works.forEach((k, v) {
            if (k is String && k.isNotEmpty) _works[k] = v?.toString() ?? k;
          });
        }
        final authors = decoded['authors'];
        if (authors is Map) {
          authors.forEach((k, v) {
            if (k is String && k.isNotEmpty) _authors[k] = v?.toString() ?? k;
          });
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[Blocklist] 读取失败：$e');
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({'works': _works, 'authors': _authors}),
      );
    } catch (e) {
      debugPrint('[Blocklist] 保存失败：$e');
    }
  }

  /// 作品屏蔽键：优先 RJ 号（大写），否则标题去空白小写。
  static String workKey({String? rjCode, String? title}) {
    final rj = rjCode?.trim().toUpperCase();
    if (rj != null && rj.isNotEmpty) return 'rj:$rj';
    final t = title?.trim().toLowerCase() ?? '';
    return 'title:$t';
  }

  static String _authorKey(String name) => name.trim().toLowerCase();

  Future<void> blockWork({String? rjCode, String? title}) async {
    await ready;
    final key = workKey(rjCode: rjCode, title: title);
    if (title == null && rjCode == null) return;
    _works[key] = (rjCode?.trim().isNotEmpty ?? false)
        ? rjCode!.trim().toUpperCase()
        : (title?.trim() ?? '');
    notifyListeners();
    await _persist();
  }

  Future<bool> unblockWork(String key) async {
    await ready;
    final removed = _works.remove(key) != null;
    if (removed) {
      notifyListeners();
      await _persist();
    }
    return removed;
  }

  Future<void> blockAuthor(String name) async {
    await ready;
    final n = name.trim();
    if (n.isEmpty) return;
    _authors[_authorKey(n)] = n;
    notifyListeners();
    await _persist();
  }

  Future<bool> unblockAuthor(String name) async {
    await ready;
    final removed = _authors.remove(_authorKey(name)) != null;
    if (removed) {
      notifyListeners();
      await _persist();
    }
    return removed;
  }

  bool isWorkBlocked({String? rjCode, String? title}) {
    final rj = rjCode?.trim().toUpperCase();
    if (rj != null && rj.isNotEmpty && _works.containsKey('rj:$rj')) {
      return true;
    }
    final t = title?.trim().toLowerCase();
    if (t != null && t.isNotEmpty && _works.containsKey('title:$t')) {
      return true;
    }
    return false;
  }

  bool isAuthorBlocked(String? name) {
    if (name == null || name.trim().isEmpty) return false;
    return _authors.containsKey(_authorKey(name));
  }

  /// 一条作品是否应被列表隐藏（命中作品键、社团名或任一 CV 名）。
  bool hidesWork(Work work) {
    if (isEmpty) return false;
    if (isWorkBlocked(rjCode: work.rjCode, title: work.title)) return true;
    if (isAuthorBlocked(work.circleName)) return true;
    for (final v in work.vasNames) {
      if (isAuthorBlocked(v)) return true;
    }
    return false;
  }

  bool hidesTrack({String? rjCode, String? title, String? artist}) {
    if (isEmpty) return false;
    return isWorkBlocked(rjCode: rjCode, title: title) ||
        isAuthorBlocked(artist);
  }

  @visibleForTesting
  void resetForTest() {
    _works.clear();
    _authors.clear();
  }
}
