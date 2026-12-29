import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 防社死模式（T-H02 总开关 + T-H03 通知栏封面策略）。
///
/// 与 [ScreenAwakeService] 同样做成静态服务 + 一个 ChangeNotifier：
/// 读取方分散在设置页、封面组件、播放内核三处，而内核（AudioPlayerHandler）
/// 不是 widget，拿不到 Provider；用静态状态 + 监听器让三处看到同一份真相。
///
/// 三项各自独立可开，但**总开关关掉时后两项一律不生效**：
/// 用户以为"防社死关了就不会有奇怪行为"，结果封面还糊着、标题还被换掉，
/// 那是最难解释的一类不一致。
class PrivacyModeSettings {
  const PrivacyModeSettings({
    this.enabled = false,
    this.blurCover = true,
    this.maskTitle = true,
    this.customTitle = defaultTitle,
    this.customArtist = '',
    this.customAlbum = '',
  });

  static const String defaultTitle = '音频';

  final bool enabled;

  /// 应用内与通知栏封面是否模糊。
  final bool blurCover;

  /// 是否把标题换成占位文本（通知栏与锁屏同时生效）。
  final bool maskTitle;
  final String customTitle;

  /// 锁屏/通知栏伪装用的艺术家与专辑名（v1.16 锁屏伪装）。
  /// 留空时艺术家隐藏、专辑回落默认；非空且总开关+替换标题开启时生效。
  final String customArtist;
  final String customAlbum;

  /// 生效的伪装艺术家：null = 不替换（显示曲目原艺术家）；空串 = 隐去（通知栏第二行留空）。
  String? artistOverride() {
    if (!enabled || !maskTitle) return null;
    final v = customArtist.trim();
    return v.isEmpty ? '' : v;
  }

  /// 生效的伪装专辑：null = 不替换。
  String? albumOverride() {
    if (!enabled || !maskTitle) return null;
    final v = customAlbum.trim();
    return v.isEmpty ? null : v;
  }

  /// 生效的标题：只有总开关开且勾了替换才换。
  String? titleOverride() => (enabled && maskTitle) ? _effectiveTitle : null;

  String get _effectiveTitle =>
      customTitle.trim().isEmpty ? defaultTitle : customTitle.trim();

  /// 通知栏第二行（artist = 社团/作者名）是否一起隐掉。
  ///
  /// 只换标题不换艺术家等于露一半：ASMR 的社团名本身就够认出来是什么作品。
  bool get hidesArtist => enabled && maskTitle;

  /// 封面是否该糊。
  bool get coverShouldBlur => enabled && blurCover;

  PrivacyModeSettings copyWith({
    bool? enabled,
    bool? blurCover,
    bool? maskTitle,
    String? customTitle,
    String? customArtist,
    String? customAlbum,
  }) => PrivacyModeSettings(
    enabled: enabled ?? this.enabled,
    blurCover: blurCover ?? this.blurCover,
    maskTitle: maskTitle ?? this.maskTitle,
    customTitle: customTitle ?? this.customTitle,
    customArtist: customArtist ?? this.customArtist,
    customAlbum: customAlbum ?? this.customAlbum,
  );
}

/// 可变状态 + 变更通知（内核侧订阅它刷新通知栏）。
class PrivacyModeStore extends ChangeNotifier {
  static const _enabledKey = 'privacy_enabled';
  static const _blurKey = 'privacy_blur_cover';
  static const _maskKey = 'privacy_mask_title';
  static const _titleKey = 'privacy_custom_title';
  static const _artistKey = 'privacy_custom_artist';
  static const _albumKey = 'privacy_custom_album';

  static final PrivacyModeStore instance = PrivacyModeStore._();

  PrivacyModeSettings _settings = const PrivacyModeSettings();

  /// 供非 widget 代码（播放内核）直接读。
  PrivacyModeSettings get current => _settings;

  bool _changedLocally = false;

  PrivacyModeStore._() {
    _ready = _load();
  }
  late final Future<void> _ready;
  Future<void> get ready => _ready;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_changedLocally) return;
    _settings = PrivacyModeSettings(
      enabled: prefs.getBool(_enabledKey) ?? false,
      blurCover: prefs.getBool(_blurKey) ?? true,
      maskTitle: prefs.getBool(_maskKey) ?? true,
      customTitle:
          prefs.getString(_titleKey) ?? PrivacyModeSettings.defaultTitle,
    );
    notifyListeners();
  }

  Future<void> _apply(PrivacyModeSettings next) async {
    _changedLocally = true;
    _settings = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, next.enabled);
    await prefs.setBool(_blurKey, next.blurCover);
    await prefs.setBool(_maskKey, next.maskTitle);
    await prefs.setString(_titleKey, next.customTitle);
    await prefs.setString(_artistKey, next.customArtist);
    await prefs.setString(_albumKey, next.customAlbum);
  }

  Future<void> setEnabled(bool v) => _apply(_settings.copyWith(enabled: v));
  Future<void> setBlurCover(bool v) => _apply(_settings.copyWith(blurCover: v));
  Future<void> setMaskTitle(bool v) => _apply(_settings.copyWith(maskTitle: v));
  Future<void> setCustomTitle(String v) =>
      _apply(_settings.copyWith(customTitle: v));

  Future<void> setCustomArtist(String v) =>
      _apply(_settings.copyWith(customArtist: v));
  Future<void> setCustomAlbum(String v) =>
      _apply(_settings.copyWith(customAlbum: v));

  /// 只恢复默认标题，不动其它三项（"恢复默认"按钮语义）。
  Future<void> resetTitle() =>
      _apply(_settings.copyWith(customTitle: PrivacyModeSettings.defaultTitle));

  /// 一键恢复默认伪装（标题/艺术家/专辑），不动总开关与模糊封面。
  Future<void> resetDisguise() => _apply(
    _settings.copyWith(
      customTitle: PrivacyModeSettings.defaultTitle,
      customArtist: '',
      customAlbum: '',
    ),
  );

  @visibleForTesting
  void debugReset() {
    _settings = const PrivacyModeSettings();
    _changedLocally = false;
  }

  /// 测试用：绕过"本次已改过"守卫重新读盘（等价于冷启动一次）。
  @visibleForTesting
  Future<void> reloadForTest() async {
    _changedLocally = false;
    await _load();
  }
}
