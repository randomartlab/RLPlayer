import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tts_backend.dart';

/// 中文配音（TTS）设置：配音方式、原声压低程度、VoiceBag 地址。
///
/// 与 [PrivacyModeStore] 一样做全局单例 + ChangeNotifier：播放内核与设置页
/// 读的是同一份真相。默认值对齐竞品页：内置后端 = VoiceBag、压低 90%。
class TtsSettings {
  const TtsSettings({
    this.backendId = TtsBackendRegistry.voicebag,
    this.duckLevel = defaultDuckLevel,
    this.voiceBagUrl = VoiceBagBackend.defaultBaseUrl,
  });

  /// 默认原声压低程度 90%（竞品页滑杆默认值）。
  static const double defaultDuckLevel = 0.90;

  final String backendId;

  /// 0.0 = 不压低；1.0 = 配音期间原声静音。只有配音正在出声时生效。
  final double duckLevel;

  final String voiceBagUrl;

  /// 生效的 duck 乘子：0% → 1.0（不压低），100% → 0.0（原声静音）。
  double get duckFactor => (1.0 - duckLevel).clamp(0.0, 1.0);

  int get duckPercent => (duckLevel * 100).round();

  TtsSettings copyWith({String? backendId, double? duckLevel, String? voiceBagUrl}) =>
      TtsSettings(
        backendId: backendId ?? this.backendId,
        duckLevel: duckLevel ?? this.duckLevel,
        voiceBagUrl: voiceBagUrl ?? this.voiceBagUrl,
      );
}

class TtsSettingsStore extends ChangeNotifier {
  static const String _backendKey = 'tts_backend_id';
  static const String _duckKey = 'tts_duck_level';
  static const String _voiceBagUrlKey = 'tts_voicebag_url';

  static final TtsSettingsStore instance = TtsSettingsStore._();

  TtsSettings _settings = const TtsSettings();
  TtsSettings get current => _settings;

  bool _changedLocally = false;

  TtsSettingsStore._() {
    _ready = _load();
  }
  late final Future<void> _ready;
  Future<void> get ready => _ready;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_changedLocally) return;
      final storedBackend = prefs.getString(_backendKey);
      _settings = TtsSettings(
        backendId: storedBackend == TtsBackendRegistry.voicebag
            ? storedBackend!
            : TtsBackendRegistry.voicebag,
        duckLevel: ((prefs.getDouble(_duckKey) ?? TtsSettings.defaultDuckLevel))
            .clamp(0.0, 1.0)
            .toDouble(),
        voiceBagUrl: prefs.getString(_voiceBagUrlKey) ??
            VoiceBagBackend.defaultBaseUrl,
      );
      notifyListeners();
    } catch (e) {
      debugPrint('[TTS] 设置读取失败，使用默认值：$e');
    }
  }

  Future<void> _apply(TtsSettings next) async {
    _changedLocally = true;
    _settings = next;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_backendKey, next.backendId);
      await prefs.setDouble(_duckKey, next.duckLevel);
      await prefs.setString(_voiceBagUrlKey, next.voiceBagUrl);
    } catch (e) {
      debugPrint('[TTS] 设置保存失败：$e');
    }
  }

  Future<void> setBackendId(String id) =>
      _apply(_settings.copyWith(backendId: id));

  Future<void> setDuckLevel(double value) => _apply(
    _settings.copyWith(duckLevel: value.clamp(0.0, 1.0).toDouble()),
  );

  Future<void> setVoiceBagUrl(String value) =>
      _apply(_settings.copyWith(voiceBagUrl: VoiceBagBackend.normalizeBaseUrl(value)));

  @visibleForTesting
  void debugReset() {
    _settings = const TtsSettings();
    _changedLocally = false;
  }

  @visibleForTesting
  Future<void> reloadForTest() async {
    _changedLocally = false;
    await _load();
  }
}
