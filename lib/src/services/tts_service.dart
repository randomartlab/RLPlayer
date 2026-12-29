import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'tts_backend.dart';
import 'tts_settings.dart';

/// 中文配音服务：后端探测、合成、缓存与最近错误。
///
/// 全局单例：设置页的「重新探测 / 断开」与播放页的逐句合成读同一份状态。
class TtsService extends ChangeNotifier {
  TtsService({TtsSettings? settings, TtsBackend? backend})
    : _settings = settings ?? const TtsSettings(),
      _backend = backend {
    _syncBackend();
  }

  static final TtsService instance = TtsService();

  TtsSettings _settings;
  TtsBackend? _backend;

  TtsBackendStatus _status = TtsBackendStatus.unknown;
  String? _detail;
  String? _lastError;
  int _generation = 0;
  bool _disposed = false;

  final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  static const int maxCacheEntries = 24;

  TtsSettings get settings => _settings;
  TtsBackend get backend => _backend ??= TtsBackendRegistry.create(
    _settings.backendId,
    baseUrl: _settings.voiceBagUrl,
  );

  TtsBackendStatus get status => _status;
  String? get detail => _detail;
  String? get lastError => _lastError;

  /// 就绪文案：竞品页「模型已就绪（约 145MB）」在 HTTP 路线下的对应表达。
  String get statusLine => switch (_status) {
    TtsBackendStatus.ready => '后端已就绪（VoiceBag 本机 HTTP）',
    TtsBackendStatus.probing => '正在探测 VoiceBag…',
    TtsBackendStatus.unreachable => '未连接到 VoiceBag',
    TtsBackendStatus.unknown => '尚未探测',
  };

  void applySettings(TtsSettings next) {
    final urlChanged = next.voiceBagUrl != _settings.voiceBagUrl ||
        next.backendId != _settings.backendId;
    _settings = next;
    if (urlChanged) {
      _backend = null;
      _status = TtsBackendStatus.unknown;
      _detail = null;
      _cache.clear();
    }
    notifyListeners();
  }

  void _syncBackend() {
    _backend ??= TtsBackendRegistry.create(
      _settings.backendId,
      baseUrl: _settings.voiceBagUrl,
    );
  }

  Future<TtsHealth> probe() async {
    _syncBackend();
    final generation = ++_generation;
    _status = TtsBackendStatus.probing;
    _detail = null;
    notifyListeners();
    TtsHealth health;
    try {
      health = await backend.probe();
    } catch (e) {
      health = TtsHealth(TtsBackendStatus.unreachable, detail: '$e');
    }
    if (generation == _generation && !_disposed) {
      _status = health.status;
      _detail = health.detail;
      if (health.isReady) _lastError = null;
      notifyListeners();
    }
    return health;
  }

  /// 断开 = 清掉可达状态与合成缓存（模型在 VoiceBag 那边，不由我们删）。
  void disconnect() {
    _generation++;
    _status = TtsBackendStatus.unknown;
    _detail = null;
    _lastError = null;
    _cache.clear();
    notifyListeners();
  }

  void clearError() {
    if (_lastError == null) return;
    _lastError = null;
    notifyListeners();
  }

  void _recordError(String message) {
    _lastError = message;
    _status = TtsBackendStatus.unreachable;
    if (!_disposed) notifyListeners();
  }

  /// 合成一句（带最近使用缓存）。
  Future<Uint8List> synthesize(String text, {Duration? timeout}) async {
    _syncBackend();
    final key = text.trim();
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached; // 最近使用放队尾。
      return cached;
    }
    try {
      final bytes = await backend.synthesize(key, timeout: timeout);
      _cache[key] = bytes;
      while (_cache.length > maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      _status = TtsBackendStatus.ready;
      _lastError = null;
      if (!_disposed) notifyListeners();
      return bytes;
    } on TtsBackendException catch (e) {
      _recordError(e.message);
      rethrow;
    } catch (e) {
      _recordError('$e');
      rethrow;
    }
  }

  @visibleForTesting
  void clearCache() => _cache.clear();

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
