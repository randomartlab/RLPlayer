import 'package:flutter/foundation.dart';
import '../services/screen_awake_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 偏好设置（PRD §5.10 偏好页分组，M11 元数据源控制）。
class PreferencesProvider extends ChangeNotifier {
  static const _metaEnabledKey = 'pref_meta_enabled';
  static const _wifiOnlyKey = 'pref_wifi_only';
  static const _subtitleDefaultKey = 'pref_subtitle_default';
  static const _dlsiteProxyKey = 'pref_dlsite_proxy';
  static const _resumePromptKey = 'pref_resume_prompt';

  /// 整篇翻译完成后自动把双语字幕存进字幕库（T-B02）。
  static const _autoSaveTranslationKey = 'pref_auto_save_translation';

  bool _metaEnabled = true;
  bool _wifiOnly = false;
  bool _subtitleDefault = false;

  /// 冷启动恢复会话时是否先问「继续听 / 从头播放」（默认开）。
  bool _resumePromptEnabled = true;

  /// 翻译后自动存双语字幕进字幕库。**默认关**：整篇翻译会往库里写文件，
  /// 默认开着等于用户点一下就悄悄改了库内容，这种写入要显式开。
  bool _autoSaveTranslation = false;

  /// DLsite 专用代理（host:port；空 = 不走代理）。
  /// 2026-09-02：规则 VPN 用户 dlsite.com 可能未命中代理规则而直连
  /// 失败——此设置只对 DLsite 元数据请求生效，不影响系统网络。
  String _dlsiteProxy = '';

  bool get metaEnabled => _metaEnabled;
  bool get wifiOnly => _wifiOnly;
  bool get subtitleDefault => _subtitleDefault;
  bool get resumePromptEnabled => _resumePromptEnabled;
  bool get autoSaveTranslation => _autoSaveTranslation;
  String get dlsiteProxy => _dlsiteProxy;

  PreferencesProvider() {
    _load();
  }

  /// 本次会话内用户是否已改过任一项。
  ///
  /// 竞态保护（E-F03）：`_load()` 是异步的，如果用户在它返回前就拨了开关，
  /// load 回来后会把用户刚选的值覆盖成磁盘上的旧值 —— 表现为"设置点了没生效"。
  bool _changedLocally = false;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_changedLocally) {
      debugPrint('[Prefs] 用户本次已改过设置，跳过异步 load 回写（防覆盖）');
      return;
    }
    _metaEnabled = prefs.getBool(_metaEnabledKey) ?? true;
    _wifiOnly = prefs.getBool(_wifiOnlyKey) ?? false;
    _subtitleDefault = prefs.getBool(_subtitleDefaultKey) ?? false;
    _autoSaveTranslation = prefs.getBool(_autoSaveTranslationKey) ?? false;
    _dlsiteProxy = prefs.getString(_dlsiteProxyKey) ?? '';
    _resumePromptEnabled = prefs.getBool(_resumePromptKey) ?? true;
    notifyListeners();
  }

  Future<void> setMetaEnabled(bool v) async {
    _changedLocally = true;
    _metaEnabled = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(_metaEnabledKey, v);
  }

  Future<void> setWifiOnly(bool v) async {
    _changedLocally = true;
    _wifiOnly = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(_wifiOnlyKey, v);
  }

  Future<void> setSubtitleDefault(bool v) async {
    _changedLocally = true;
    _subtitleDefault = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(_subtitleDefaultKey, v);
  }

  /// 播放时屏幕常亮（T-A07）。
  ///
  /// getter 直接转发 [ScreenAwakeService.enabled]，本类不再存一份：
  /// 两处各存就会出现「设置页显示开着、内核以为关着」的漂移，
  /// 而这类不一致只能靠装机才能发现。
  bool get keepScreenAwake => ScreenAwakeService.enabled;

  Future<void> setKeepScreenAwake(bool v) async {
    _changedLocally = true;
    await ScreenAwakeService.setEnabled(v);
    notifyListeners();
  }

  Future<void> setResumePromptEnabled(bool v) async {
    _changedLocally = true;
    _resumePromptEnabled = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(_resumePromptKey, v);
  }

  Future<void> setAutoSaveTranslation(bool v) async {
    _changedLocally = true;
    _autoSaveTranslation = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(_autoSaveTranslationKey, v);
  }

  Future<void> setDlsiteProxy(String v) async {
    _changedLocally = true;
    final trimmed = v.trim().replaceAll(RegExp(r'^https?://'), '');
    _dlsiteProxy = trimmed;
    notifyListeners();
    (await SharedPreferences.getInstance()).setString(_dlsiteProxyKey, trimmed);
  }
}
