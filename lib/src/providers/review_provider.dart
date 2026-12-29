import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_provider.dart';
import 'mirror_provider.dart';
import '../services/work_identity.dart';

class WorkReview {
  const WorkReview({
    this.progress,
    this.rating,
    this.text = '',
    this.pending = false,
    this.error,
  });
  final String? progress;
  final int? rating;
  final String text;
  final bool pending;
  final String? error;
  bool get isEmpty => progress == null && rating == null && text.trim().isEmpty;
  Map<String, dynamic> toJson() => {
    'progress': progress,
    'rating': rating,
    'text': text,
    'pending': pending,
  };
  factory WorkReview.fromJson(Map<String, dynamic> j) => WorkReview(
    progress: j['progress'] == 'none' || j['progress'] == ''
        ? null
        : j['progress'] as String?,
    rating: int.tryParse('${j['rating']}'),
    text: '${j['text'] ?? ''}',
    pending: j['pending'] == true,
  );
}

/// Each account owns its durable pending edits. Only the latest revision can
/// acknowledge an edit while an earlier request is in flight.
class ReviewProvider extends ChangeNotifier {
  ReviewProvider(this.mirror, this.library) {
    mirror.addListener(_sessionChanged);
    _sessionChanged();
  }
  final MirrorProvider mirror;
  final LibraryProvider library;
  String _owner = '';
  final Map<String, WorkReview> _reviews = {};
  final Set<String> _loaded = {}, _loading = {}, _sending = {};
  final Map<String, int> _revisions = {};
  final Map<String, Future<void>> _loads = {};
  Timer? _retry;
  bool _disposed = false;
  Future<void> _ready = Future.value();
  String _key(String code, int? serverId) =>
      '${serverId ?? ''}|${canonicalWorkKey(code) ?? code}';
  WorkReview review(String code, int? serverId) =>
      _reviews[_key(code, serverId)] ?? const WorkReview();

  void _sessionChanged() {
    if (_owner == mirror.accountKey) return;
    _owner = mirror.accountKey;
    _retry?.cancel();
    _loads.clear();
    _reviews.clear();
    _loaded.clear();
    _loading.clear();
    _sending.clear();
    _revisions.clear();
    _ready = _restore(_owner);
  }

  Future<void> _restore(String owner) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('work_reviews_v2_$owner');
    if (_disposed || _owner != owner) return;
    if (raw != null) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in data.entries) {
          _reviews[e.key] = WorkReview.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      } catch (_) {
        /* Legacy local status is still available below. */
      }
    }
    notifyListeners();
    if (mirror.hasAnyLogin) {
      for (final key in _reviews.keys.toList()) {
        if (_reviews[key]!.pending) unawaited(_send(key, owner));
      }
    }
  }

  Future<void> _persist(String owner) async {
    if (_owner != owner) return;
    final snapshot = jsonEncode(
      _reviews.map((k, v) => MapEntry(k, v.toJson())),
    );
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('work_reviews_v2_$owner', snapshot))
      throw StateError('未能保存评价，请检查存储空间');
  }

  Future<void> load(String code, int? serverId, {bool force = false}) async {
    await _ready;
    final key = _key(code, serverId);
    final existing = _loads[key];
    if (existing != null) return existing;
    final operation = _load(code, serverId, force: force);
    _loads[key] = operation;
    try {
      await operation;
    } finally {
      if (identical(_loads[key], operation)) _loads.remove(key);
    }
  }

  Future<void> _load(String code, int? serverId, {bool force = false}) async {
    await _ready;
    final key = _key(code, serverId), owner = _owner;
    if (_loading.contains(key) || (!force && _loaded.contains(key))) return;
    _loading.add(key);
    final revision = _revisions[key] ?? 0;
    try {
      if (mirror.hasAnyLogin &&
          serverId != null &&
          _reviews[key]?.pending != true) {
        final work = await mirror.withLoginHost((api) => api.getWork(serverId));
        if (_owner != owner || (_revisions[key] ?? 0) != revision || _disposed)
          return;
        if (work != null)
          _reviews[key] = WorkReview(
            progress: work.progress,
            rating: work.myRating == 0 ? null : work.myRating,
            text: work.reviewText ?? '',
          );
      } else if (!mirror.hasAnyLogin && !_reviews.containsKey(key)) {
        final row = await library.database?.getWorkStatus(code);
        if (_owner != owner || (_revisions[key] ?? 0) != revision || _disposed)
          return;
        if (row != null)
          _reviews[key] = WorkReview.fromJson({
            'progress': row['status'],
            'rating': row['rating'],
          });
      }
      _loaded.add(key);
      await _persist(owner);
    } finally {
      if (_owner == owner && !_disposed) {
        _loading.remove(key);
        notifyListeners();
      }
    }
  }

  Future<void> save(String code, int? serverId, WorkReview value) async {
    await _ready;
    final key = _key(code, serverId), owner = _owner;
    _revisions[key] = (_revisions[key] ?? 0) + 1;
    _reviews[key] = WorkReview(
      progress: value.progress,
      rating: value.rating,
      text: value.text,
      pending: mirror.hasAnyLogin && serverId != null,
    );
    notifyListeners();
    await _persist(owner); // Persist intent before sending anything.
    if (_owner != owner || _disposed) return;
    final db = library.database;
    if (value.isEmpty) {
      await db?.clearWorkStatus(code);
    } else {
      await db?.setWorkStatus(
        code,
        value.progress ?? 'none',
        rating: value.rating,
      );
    }
    library.statusChanged();
    if (mirror.hasAnyLogin && serverId != null) await _send(key, owner);
  }

  Future<void> retry(String code, int? serverId) async {
    await _ready;
    await _send(_key(code, serverId), _owner);
  }

  Future<void> _send(String key, String owner) async {
    if (_disposed || _owner != owner || _sending.contains(key)) return;
    final id = int.tryParse(key.split('|').first);
    if (id == null || !mirror.hasAnyLogin) return;
    _sending.add(key);
    try {
      while (_owner == owner && !_disposed && _reviews[key]?.pending == true) {
        final value = _reviews[key]!, revision = _revisions[key] ?? 0;
        try {
          final ok = value.isEmpty
              ? await mirror.deleteReview(id)
              : await mirror.saveReviewProgress(
                  id,
                  progress: value.progress,
                  rating: value.rating,
                  reviewText: value.text,
                );
          if (ok != true) throw StateError('登录会话已变化，请重新登录后重试');
          if (_owner != owner || _disposed) return;
          if ((_revisions[key] ?? 0) != revision) continue;
          final confirmed = await mirror.withLoginHost(
            (api) => api.getWork(id),
          );
          if (confirmed == null ||
              confirmed.progress != value.progress ||
              (confirmed.myRating == 0 ? null : confirmed.myRating) !=
                  value.rating ||
              (confirmed.reviewText ?? '') != value.text) {
            throw StateError('服务器尚未确认评价更新');
          }
          if (_disposed || _owner != owner) return;
          if ((_revisions[key] ?? 0) != revision) continue;
          _reviews[key] = WorkReview(
            progress: value.progress,
            rating: value.rating,
            text: value.text,
          );
          await _persist(owner);
        } catch (e) {
          if (_disposed || _owner != owner) return;
          if ((_revisions[key] ?? 0) != revision) continue;
          _reviews[key] = WorkReview(
            progress: value.progress,
            rating: value.rating,
            text: value.text,
            pending: true,
            error: '同步失败，已保存在本机',
          );
          await _persist(owner);
          _retry?.cancel();
          _retry = Timer(const Duration(seconds: 30), () {
            for (final k in _reviews.keys.toList()) {
              if (_reviews[k]!.pending) unawaited(_send(k, owner));
            }
          });
          break;
        }
      }
    } finally {
      if (_owner == owner && !_disposed) {
        _sending.remove(key);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    mirror.removeListener(_sessionChanged);
    super.dispose();
  }
}
