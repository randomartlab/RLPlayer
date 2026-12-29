import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'ref_audio_processor.dart';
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
  TtsBackend get backend => _backend ??= _createBackend();

  TtsBackend _createBackend() => TtsBackendRegistry.create(
    _settings.backendId,
    baseUrl: _settings.voiceBagUrl,
    zipVoiceUrl: _settings.zipVoiceUrl,
  );

  TtsBackendStatus get status => _status;
  String? get detail => _detail;
  String? get lastError => _lastError;

  /// 就绪文案：竞品页「模型已就绪（约 145MB）」在 HTTP 路线下的对应表达。
  String get statusLine {
    final name = backend.id == TtsBackendRegistry.zipvoice ? 'ZipVoice' : 'VoiceBag';
    return switch (_status) {
      TtsBackendStatus.ready => '后端已就绪（$name 本机 HTTP）',
      TtsBackendStatus.probing => '正在探测 $name…',
      TtsBackendStatus.unreachable => '未连接到 $name',
      TtsBackendStatus.unknown => '尚未探测',
    };
  }

  void applySettings(TtsSettings next) {
    final before = _settings;
    final endpointChanged = next.voiceBagUrl != before.voiceBagUrl ||
        next.zipVoiceUrl != before.zipVoiceUrl ||
        next.backendId != before.backendId;
    final voiceRecipeChanged = next.refAudioPath != before.refAudioPath ||
        next.refText != before.refText ||
        next.refDenoise != before.refDenoise ||
        next.refTrimSilence != before.refTrimSilence ||
        next.language != before.language;
    _settings = next;
    if (endpointChanged) {
      _backend = null;
      _status = TtsBackendStatus.unknown;
      _detail = null;
      _cache.clear();
    } else if (voiceRecipeChanged) {
      // 参考音/语种变了：旧语音缓存不再对应当前音色。
      _cache.clear();
    }
    notifyListeners();
  }

  void _syncBackend() {
    _backend ??= _createBackend();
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
      final options = await _optionsForBackend();
      final bytes = await backend.synthesize(key, timeout: timeout, options: options);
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

  /// ZipVoice 等 referenceText 后端：读取参考音并按 F12/F13 设置预处理。
  /// VoiceBag 路线返回 null（音色由 VoiceBag 自行管理）。
  Future<TtsSynthesisOptions?> _optionsForBackend() async {
    if (!backend.capabilities.referenceText) return null;
    final s = _settings;
    final path = s.refAudioPath.trim();
    final refText = s.refText.trim();
    if (path.isEmpty) {
      throw const TtsBackendException('请先在设置里填写参考音 WAV 文件路径');
    }
    if (refText.isEmpty) {
      throw const TtsBackendException('请先在设置里填写与参考音逐字一致的参考文本');
    }
    Uint8List raw;
    try {
      final file = File(path);
      if (!await file.exists()) {
        throw const TtsBackendException('参考音文件不存在');
      }
      if (await file.length() > 64 * 1024 * 1024) {
        throw const TtsBackendException('参考音文件过大（上限 64MB）');
      }
      raw = await file.readAsBytes();
      final processed = RefAudioProcessor.process(
        raw,
        denoise: s.refDenoise,
        trimSilence: s.refTrimSilence,
      );
      return TtsSynthesisOptions(
        referenceText: refText,
        referenceAudioWav: processed.wav,
        language: s.language,
      );
    } on TtsBackendException catch (e) {
      _recordError(e.message);
      rethrow;
    } on FormatException catch (e) {
      final message = '参考音无法处理：${e.message}';
      _recordError(message);
      throw TtsBackendException(message);
    } on FileSystemException catch (e) {
      final message = '参考音读取失败：${e.message}';
      _recordError(message);
      throw TtsBackendException(message);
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
