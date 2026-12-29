import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/providers/theme_mode.dart';
import 'package:kiko_local/src/providers/theme_provider.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _contrast(Color a, Color b) {
  double channel(int v) {
    final s = v / 255;
    return s <= 0.03928 ? s / 12.92 : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
  }

  double lum(Color c) =>
      0.2126 * channel((c.r * 255).round()) +
      0.7152 * channel((c.g * 255).round()) +
      0.0722 * channel((c.b * 255).round());
  final x = lum(a);
  final y = lum(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every telegram accent derives readable light and dark schemes', () {
    for (final accent in tgAccentColors.values) {
      for (final brightness in Brightness.values) {
        final s = AppTheme.buildAccentScheme(accent, brightness);
        expect(s.brightness, brightness);
        // 浅黄/亮紫等做图标对比度不足 3:1 时会被自动压暗/提亮，但必须与所选色同色相。
        final hsl = HSLColor.fromColor(Color(accent));
        final primaryHsl = HSLColor.fromColor(s.primary);
        expect(
          (hsl.hue - primaryHsl.hue).abs().clamp(0, 360),
          lessThan(2.0),
          reason: 'accent ${accent.toRadixString(16)} hue kept',
        );
        expect(
          _contrast(s.primary, s.surface),
          greaterThanOrEqualTo(3.0),
          reason: 'accent ${accent.toRadixString(16)} icon contrast',
        );
        expect(_contrast(s.onPrimary, s.primary), greaterThan(4.5),
            reason: 'accent ${accent.toRadixString(16)} onPrimary');
        expect(_contrast(s.onSurface, s.surface), greaterThan(7.0));
        expect(_contrast(s.onPrimaryContainer, s.primaryContainer),
            greaterThan(4.5),
            reason: 'accent ${accent.toRadixString(16)} container');
        if (brightness == Brightness.dark) {
          expect(s.surface, const Color(0xFF212121));
        } else {
          expect(s.surface, const Color(0xFFFFFFFF));
        }
      }
    }
  });

  test('classic themes keep their old surfaces', () {
    final light = AppTheme.getColorScheme(ColorSchemeType.oceanBlue, false);
    final dark = AppTheme.getColorScheme(ColorSchemeType.oceanBlue, true);
    expect(light.surface, const Color(0xFFF7F9FB));
    expect(dark.surface, const Color(0xFF10171C));
  });

  test('accent selection follows separate light and dark choices', () {
    const presets = ThemeSettings(colorSchemeType: ColorSchemeType.tgTeal);
    expect(presets.accentFor(dark: false), 0xFF009688);
    expect(presets.accentFor(dark: true), 0xFF009688);

    const separate = ThemeSettings(
      colorSchemeType: ColorSchemeType.tgTeal,
      useSeparateAccent: true,
      customAccentDark: 0xFFE53935,
    );
    expect(separate.accentFor(dark: false), 0xFF009688);
    expect(separate.accentFor(dark: true), 0xFFE53935);

    const legacy = ThemeSettings(colorSchemeType: ColorSchemeType.forestGreen);
    expect(legacy.accentFor(dark: false), isNull);
    const dyn = ThemeSettings(colorSchemeType: ColorSchemeType.dynamic);
    expect(dyn.accentFor(dark: true), isNull);
  });

  test('provider persists custom accent and separate switch', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = ThemeSettingsProvider();
    await Future<void>.delayed(Duration.zero);
    await provider.setUseSeparateAccent(true);
    await provider.setAccentColor(0xFF3390EC, dark: false);
    await provider.setAccentColor(0xFFE53935, dark: true);
    expect(provider.settings.colorSchemeType, ColorSchemeType.custom);
    expect(provider.settings.customAccentLight, 0xFF3390EC);
    expect(provider.settings.customAccentDark, 0xFFE53935);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('accent_light'), 0xFF3390EC);
    expect(prefs.getInt('accent_dark'), 0xFFE53935);
    expect(prefs.getBool('separate_accent'), isTrue);
    expect(prefs.getInt('color_scheme_type'), ColorSchemeType.custom.index);

    final reloaded = ThemeSettingsProvider();
    await Future<void>.delayed(Duration.zero);
    expect(reloaded.settings.customAccentDark, 0xFFE53935);
    expect(reloaded.settings.useSeparateAccent, isTrue);

    await reloaded.resetToDefault();
    expect(prefs.containsKey('accent_light'), isFalse);
  });

  test('legacy indices stay stable after appending telegram accents', () {
    expect(ColorSchemeType.values[0], ColorSchemeType.oceanBlue);
    expect(ColorSchemeType.values[10], ColorSchemeType.dynamic);
    expect(ColorSchemeType.values[11], ColorSchemeType.tgBlue);
    expect(ColorSchemeType.values.last, ColorSchemeType.custom);
  });
}
