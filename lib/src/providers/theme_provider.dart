import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme_mode.dart';

/// 主题设置状态（KikoFlu `theme_provider.dart` 移植，provider/ChangeNotifier 版）。
class ThemeSettings {
  final AppThemeMode themeMode;
  final ColorSchemeType colorSchemeType;

  /// 亮色/暗色各自的自选强调色（0xAARRGGBB）；未选为 null。
  final int? customAccentLight;
  final int? customAccentDark;

  /// 亮色与暗色是否使用不同强调色。
  final bool useSeparateAccent;

  const ThemeSettings({
    this.themeMode = AppThemeMode.system,
    this.colorSchemeType = ColorSchemeType.oceanBlue,
    this.customAccentLight,
    this.customAccentDark,
    this.useSeparateAccent = false,
  });

  static const Object _unset = Object();

  ThemeSettings copyWith({
    AppThemeMode? themeMode,
    ColorSchemeType? colorSchemeType,
    Object? customAccentLight = _unset,
    Object? customAccentDark = _unset,
    bool? useSeparateAccent,
  }) {
    return ThemeSettings(
      themeMode: themeMode ?? this.themeMode,
      colorSchemeType: colorSchemeType ?? this.colorSchemeType,
      customAccentLight: identical(customAccentLight, _unset)
          ? this.customAccentLight
          : customAccentLight as int?,
      customAccentDark: identical(customAccentDark, _unset)
          ? this.customAccentDark
          : customAccentDark as int?,
      useSeparateAccent: useSeparateAccent ?? this.useSeparateAccent,
    );
  }

  /// 某个明暗侧实际生效的强调色；经典预设与动态取色返回 null（走旧路径）。
  int? accentFor({required bool dark}) {
    final type = colorSchemeType;
    if (!type.usesAccentPalette) return null;
    final preset = type.presetAccent;
    final custom = dark
        ? (customAccentDark ?? customAccentLight)
        : (customAccentLight ?? customAccentDark);
    if (useSeparateAccent) {
      // 双色模式：这一侧只认自己那份自选色，没选过就回落到当前预设。
      final own = dark ? customAccentDark : customAccentLight;
      return own ?? preset ?? defaultAccentColor;
    }
    if (type == ColorSchemeType.custom) {
      return custom ?? defaultAccentColor;
    }
    return preset;
  }

  ThemeMode toThemeMode() {
    switch (themeMode) {
      case AppThemeMode.system:
        return ThemeMode.system;
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
    }
  }
}

/// 主题设置控制器：持久化至 SharedPreferences。
class ThemeSettingsProvider extends ChangeNotifier {
  static const String _themeModeKey = 'theme_mode';
  static const String _colorSchemeTypeKey = 'color_scheme_type';
  static const String _accentLightKey = 'accent_light';
  static const String _accentDarkKey = 'accent_dark';
  static const String _separateAccentKey = 'separate_accent';

  ThemeSettings _settings = const ThemeSettings();
  bool _loaded = false;
  bool _changedLocally = false;

  ThemeSettings get settings => _settings;

  ThemeSettingsProvider() {
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();

    final themeModeIndex = prefs.getInt(_themeModeKey) ?? 0;
    final colorSchemeTypeIndex = prefs.getInt(_colorSchemeTypeKey) ?? 0;
    if (_loaded && _changedLocally) return;
    _loaded = true;

    _settings = ThemeSettings(
      themeMode: AppThemeMode.values[themeModeIndex.clamp(
        0,
        AppThemeMode.values.length - 1,
      )],
      colorSchemeType: ColorSchemeType.values[colorSchemeTypeIndex.clamp(
        0,
        ColorSchemeType.values.length - 1,
      )],
      customAccentLight: prefs.getInt(_accentLightKey),
      customAccentDark: prefs.getInt(_accentDarkKey),
      useSeparateAccent: prefs.getBool(_separateAccentKey) ?? false,
    );
    notifyListeners();
  }

  Future<void> setThemeMode(AppThemeMode mode) async {
    _changedLocally = true;
    _settings = _settings.copyWith(themeMode: mode);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_themeModeKey, mode.index);
  }

  Future<void> setColorSchemeType(ColorSchemeType type) async {
    _changedLocally = true;
    _settings = _settings.copyWith(colorSchemeType: type);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_colorSchemeTypeKey, type.index);
  }

  /// 自选强调色：亮色或暗色侧写入 [color] 并把主题切到 custom。
  Future<void> setCustomAccent(int color, {required bool dark}) async {
    _changedLocally = true;
    _settings = _settings.copyWith(
      colorSchemeType: ColorSchemeType.custom,
      customAccentLight: dark ? _settings.customAccentLight : color,
      customAccentDark: dark ? color : _settings.customAccentDark,
    );
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(dark ? _accentDarkKey : _accentLightKey, color);
    await prefs.setInt(_colorSchemeTypeKey, ColorSchemeType.custom.index);
  }

  /// 从色板或自选颜色里挑一个强调色。未开启双强调色时全局生效并尽量
  /// 落回同名预设；开启后只改 [dark] 指定的一侧。自选十六进制色不在
  /// 预设表里，会写入对应侧并切到 custom。
  Future<void> setAccentColor(int color, {required bool dark}) async {
    if (!_settings.useSeparateAccent) {
      final type = _settings.colorSchemeType;
      if (type.usesAccentPalette) {
        if (type.presetAccent == color) return;
        for (final entry in tgAccentColors.entries) {
          if (entry.value == color) {
            await setColorSchemeType(entry.key);
            return;
          }
        }
      }
      await setCustomAccent(color, dark: dark);
      return;
    }
    await setCustomAccent(color, dark: dark);
  }

  Future<void> setUseSeparateAccent(bool value) async {
    _changedLocally = true;
    _settings = _settings.copyWith(useSeparateAccent: value);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_separateAccentKey, value);
  }

  Future<void> resetToDefault() async {
    _changedLocally = true;
    _settings = const ThemeSettings();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_themeModeKey, AppThemeMode.system.index);
    await prefs.setInt(_colorSchemeTypeKey, ColorSchemeType.oceanBlue.index);
    await prefs.remove(_accentLightKey);
    await prefs.remove(_accentDarkKey);
    await prefs.remove(_separateAccentKey);
  }
}
