import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/providers/player_lyric_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 字幕样式三档（T-B03）：默认值、区间钳制、活跃/非活跃联动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('默认值与 PRD/ kikoflu 对齐', () {
    test('未设置过时就是默认值（默认接入不改观感）', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero); // 等 _load 完成
      expect(p.settings.fullActiveFontSize, 18.0);
      expect(p.settings.fullInactiveFontSize, 16.0);
      expect(p.settings.fullLineHeight, 1.5);
      expect(p.settings.smallFontSize, 14.0);
      expect(p.settings.miniFontSize, 11.0);
    });

    test('load 会读回上次保存的值', () async {
      SharedPreferences.setMockInitialValues({
        'player_lyric_fullActiveFontSize': 22.0,
      });
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      expect(p.settings.fullActiveFontSize, 22.0);
    });
  });

  group('区间钳制', () {
    test('字号超出上限被夹住（防撑破 16dp 的迷你条那一行）', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setMiniFontSize(99);
      expect(p.settings.miniFontSize, LyricStyleRange.miniFont.max);
      await p.setMiniFontSize(1);
      expect(p.settings.miniFontSize, LyricStyleRange.miniFont.min);
    });

    test('每档区间都在"渲染得下"的范围内（数值本身要自洽）', () {
      for (final range in [
        LyricStyleRange.miniFont,
        LyricStyleRange.smallFont,
        LyricStyleRange.fullFont,
        LyricStyleRange.miniLineHeight,
        LyricStyleRange.smallLineHeight,
        LyricStyleRange.fullLineHeight,
      ]) {
        expect(range.min, lessThan(range.max));
        expect(range.clampValue(range.min), range.min);
        expect(range.clampValue(range.max), range.max);
      }
      // 迷你条那一行只有 16dp：字号上限再高就必然溢出。
      expect(LyricStyleRange.miniFont.max, lessThanOrEqualTo(18));
    });
  });

  group('活跃行带动非活跃行', () {
    test('非活跃恒为活跃 −2（两档分别调会出现非活跃比活跃大）', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setFullActiveFontSize(26);
      expect(p.settings.fullActiveFontSize, 26.0);
      expect(p.settings.fullInactiveFontSize, 24.0);
    });

    test('活跃行推到下限，非活跃行仍在区间内且严格小于活跃行', () async {
      // 守的就是这条不变量：非活跃 = 活跃 −2 不能因为夹到区间下限
      // 而变得跟活跃行一样大——那样"当前行"的强调就没了。下限因此取 14。
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setFullActiveFontSize(LyricStyleRange.fullFont.min);
      expect(p.settings.fullActiveFontSize, LyricStyleRange.fullFont.min);
      // 参照系是非活跃行自己的区间，不是活跃行那档。
      expect(
        p.settings.fullInactiveFontSize,
        greaterThanOrEqualTo(LyricStyleRange.fullInactiveFont.min),
      );
      expect(
        p.settings.fullInactiveFontSize,
        lessThan(p.settings.fullActiveFontSize),
      );
    });

    test('两档区间必须允许 −2 的差恒成立（否则下限处会相等）', () {
      expect(
        LyricStyleRange.fullFont.min - 2,
        greaterThanOrEqualTo(LyricStyleRange.fullInactiveFont.min),
      );
      expect(
        LyricStyleRange.fullFont.max - 2,
        lessThanOrEqualTo(LyricStyleRange.fullInactiveFont.max),
      );
    });

    test('想调到比下限更小的字号时，两档都停在合法值而不是相等', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setFullActiveFontSize(1); // 明显越界
      expect(p.settings.fullActiveFontSize, LyricStyleRange.fullFont.min);
      expect(
        p.settings.fullInactiveFontSize,
        lessThan(p.settings.fullActiveFontSize),
      );
    });

    test('活跃行推到上限时两档都不越界', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setFullActiveFontSize(99);
      expect(p.settings.fullActiveFontSize, LyricStyleRange.fullFont.max);
      expect(p.settings.fullInactiveFontSize, LyricStyleRange.fullFont.max - 2);
    });
  });

  group('持久化与竞态保护', () {
    test('改完落盘，新实例读得到', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setSmallFontSize(19);
      final again = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      expect(again.settings.smallFontSize, 19.0);
    });

    test('用户本次改过后，迟到的 load 不覆盖（设置点了没生效）', () async {
      SharedPreferences.setMockInitialValues({
        'player_lyric_miniFontSize': 11.0,
      });
      final p = PlayerLyricSettingsProvider();
      // 不 await _load，直接改：模拟冷启动用户在 load 返回前就拨了滑杆。
      await p.setMiniFontSize(15);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(p.settings.miniFontSize, 15.0);
    });

    test('恢复默认清掉全部键', () async {
      final p = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      await p.setMiniFontSize(14);
      await p.setFullActiveFontSize(24);
      await p.resetToDefaults();
      expect(p.settings, const PlayerLyricSettings());
      final again = PlayerLyricSettingsProvider();
      await Future<void>.delayed(Duration.zero);
      expect(again.settings.miniFontSize, 11.0);
      expect(again.settings.fullActiveFontSize, 18.0);
    });
  });
}
