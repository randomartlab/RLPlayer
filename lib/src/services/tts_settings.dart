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
    this.zipVoiceUrl = ZipVoiceBackend.defaultBaseUrl,
    this.refAudioPath = '',
    this.refText = '',
    this.refDenoise = false,
    this.refTrimSilence = false,
    this.language = defaultLanguage,
  });

  /// ZipVoice / 多语种后端的默认语种：自动（推荐）。
  static const String defaultLanguage = 'auto';

  /// 可选的 ZipVoice 语种（F14 语种选择器）。
  static const List<({String code, String label})> languages = [
    (code: 'auto', label: '自动（推荐）'),
    (code: 'zh', label: '中文'),
    (code: 'en', label: '英文'),
    (code: 'ja', label: '日文'),
  ];

  /// 默认原声压低程度 90%（竞品页滑杆默认值）。
  static const double defaultDuckLevel = 0.90;

  final String backendId;

  /// 0.0 = 不压低；1.0 = 配音期间原声静音。只有配音正在出声时生效。
  final double duckLevel;

  final String voiceBagUrl;

  /// ZipVoice 本机/自建 HTTP 服务地址（F06 兜底后端）。
  final String zipVoiceUrl;

  /// 参考音文件绝对路径（WAV PCM16，参考音克隆用）。
  final String refAudioPath;

  /// 与参考音逐字一致的参考文本（ZipVoice 必须有）。
  final String refText;

  /// F13：参考音降噪（默认关闭）。
  final bool refDenoise;

  /// F13：首尾静音裁剪（默认关闭，保留中间停顿）。
  final bool refTrimSilence;

  /// F14：配音语言代码（仅声明 languagePicker 能力的后端使用）。
  final String language;

  String get languageLabel {
    for (final l in languages) {
      if (l.code == language) return l.label;
    }
    return languages.first.label;
  }

  /// 是否有可用的参考音输入（路径 + 逐字参考文本）。
  bool get hasReference => refAudioPath.trim().isNotEmpty && refText.trim().isNotEmpty;

  /// 生效的 duck 乘子：0% → 1.0（不压低），100% → 0.0（原声静音）。
  double get duckFactor => (1.0 - duckLevel).clamp(0.0, 1.0);

  int get duckPercent => (duckLevel * 100).round();

  TtsSettings copyWith({
    String? backendId,
    double? duckLevel,
    String? voiceBagUrl,
    String? zipVoiceUrl,
    String? refAudioPath,
    String? refText,
    bool? refDenoise,
    bool? refTrimSilence,
    String? language,
  }) => TtsSettings(
    backendId: backendId ?? this.backendId,
    duckLevel: duckLevel ?? this.duckLevel,
    voiceBagUrl: voiceBagUrl ?? this.voiceBagUrl,
    zipVoiceUrl: zipVoiceUrl ?? this.zipVoiceUrl,
    refAudioPath: refAudioPath ?? this.refAudioPath,
    refText: refText ?? this.refText,
    refDenoise: refDenoise ?? this.refDenoise,
    refTrimSilence: refTrimSilence ?? this.refTrimSilence,
    language: language ?? this.language,
  );
}

class TtsSettingsStore extends ChangeNotifier {
  static const String _backendKey = 'tts_backend_id';
  static const String _duckKey = 'tts_duck_level';
  static const String _voiceBagUrlKey = 'tts_voicebag_url';
  static const String _zipVoiceUrlKey = 'tts_zipvoice_url';
  static const String _refAudioKey = 'tts_ref_audio_path';
  static const String _refTextKey = 'tts_ref_text';
  static const String _refDenoiseKey = 'tts_ref_denoise';
  static const String _refTrimKey = 'tts_ref_trim_silence';
  static const String _languageKey = 'tts_language';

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
      final storedLang = prefs.getString(_languageKey);
      _settings = TtsSettings(
        backendId: TtsBackendRegistry.enabledIds.contains(storedBackend)
            ? storedBackend!
            : TtsBackendRegistry.voicebag,
        duckLevel: ((prefs.getDouble(_duckKey) ?? TtsSettings.defaultDuckLevel))
            .clamp(0.0, 1.0)
            .toDouble(),
        voiceBagUrl: prefs.getString(_voiceBagUrlKey) ??
            VoiceBagBackend.defaultBaseUrl,
        zipVoiceUrl: ZipVoiceBackend.normalizeBaseUrl(
          prefs.getString(_zipVoiceUrlKey) ?? ZipVoiceBackend.defaultBaseUrl,
        ),
        refAudioPath: (prefs.getString(_refAudioKey) ?? '').trim(),
        refText: prefs.getString(_refTextKey) ?? '',
        refDenoise: prefs.getBool(_refDenoiseKey) ?? false,
        refTrimSilence: prefs.getBool(_refTrimKey) ?? false,
        language: TtsSettings.languages.any((l) => l.code == storedLang)
            ? storedLang!
            : TtsSettings.defaultLanguage,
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
      await prefs.setString(_zipVoiceUrlKey, next.zipVoiceUrl);
      await prefs.setString(_refAudioKey, next.refAudioPath);
      await prefs.setString(_refTextKey, next.refText);
      await prefs.setBool(_refDenoiseKey, next.refDenoise);
      await prefs.setBool(_refTrimKey, next.refTrimSilence);
      await prefs.setString(_languageKey, next.language);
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

  Future<void> setZipVoiceUrl(String value) =>
      _apply(_settings.copyWith(zipVoiceUrl: ZipVoiceBackend.normalizeBaseUrl(value)));

  Future<void> setRefAudioPath(String value) =>
      _apply(_settings.copyWith(refAudioPath: value.trim()));

  Future<void> setRefText(String value) => _apply(_settings.copyWith(refText: value));

  Future<void> setRefDenoise(bool value) =>
      _apply(_settings.copyWith(refDenoise: value));

  Future<void> setRefTrimSilence(bool value) =>
      _apply(_settings.copyWith(refTrimSilence: value));

  Future<void> setLanguage(String code) => _apply(
    _settings.copyWith(
      language: TtsSettings.languages.any((l) => l.code == code)
          ? code
          : TtsSettings.defaultLanguage,
    ),
  );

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
