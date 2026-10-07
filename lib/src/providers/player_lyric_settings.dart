import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 字幕/歌词样式分档（T-B03）+ 封面下当前行（T-B04）的样式来源。
///
/// 三档对应三个不同密度，各要一套字号/行高：
/// - mini：迷你播放条上的那一行（高度只有 72/88dp，字号必须收着）
/// - small：竖屏播放器**封面下方**的当前行（T-B04）
/// - full：全屏歌词视图（活跃行与非活跃行字号不同）
///
/// 默认值照 KikoFlu `providers/player_lyric_style_provider.dart`，
/// 也与 PRD §4.6 的既有规格一致（全屏活跃 18 / 非活跃 16 / 行高 1.5），
/// 所以默认接入不会改变现在的观感——只有用户去设置里调才会变。
class PlayerLyricSettings {
  const PlayerLyricSettings({
    this.miniFontSize = 11.0,
    this.miniLineHeight = 1.0,
    this.smallFontSize = 14.0,
    this.smallLineHeight = 1.2,
    this.fullActiveFontSize = 18.0,
    this.fullInactiveFontSize = 16.0,
    this.fullLineHeight = 1.5,
  });

  final double miniFontSize;
  final double miniLineHeight;
  final double smallFontSize;
  final double smallLineHeight;
  final double fullActiveFontSize;
  final double fullInactiveFontSize;
  final double fullLineHeight;

  PlayerLyricSettings copyWith({
    double? miniFontSize,
    double? miniLineHeight,
    double? smallFontSize,
    double? smallLineHeight,
    double? fullActiveFontSize,
    double? fullInactiveFontSize,
    double? fullLineHeight,
  }) =>
      PlayerLyricSettings(
        miniFontSize: miniFontSize ?? this.miniFontSize,
        miniLineHeight: miniLineHeight ?? this.miniLineHeight,
        smallFontSize: smallFontSize ?? this.smallFontSize,
        smallLineHeight: smallLineHeight ?? this.smallLineHeight,
        fullActiveFontSize: fullActiveFontSize ?? this.fullActiveFontSize,
        fullInactiveFontSize: fullInactiveFontSize ?? this.fullInactiveFontSize,
        fullLineHeight: fullLineHeight ?? this.fullLineHeight,
      );
}

/// 每档的合法区间。
///
/// 定区间的理由不是"防手滑"，是这几项会互相顶：字号能调到 40 的话，
/// 迷你条那 68dp 的主行、封面下方那一行都会被撑破布局。
class LyricStyleRange {
  const LyricStyleRange(this.min, this.max);
  final double min;
  final double max;

  static const miniFont = LyricStyleRange(9, 18);
  static const miniLineHeight = LyricStyleRange(0.9, 1.8);
  static const smallFont = LyricStyleRange(10, 22);
  static const smallLineHeight = LyricStyleRange(0.9, 2.0);
  static const fullFont = LyricStyleRange(14, 30);

  /// 非活跃行**自己的**区间：它不由用户直接调，恒等于活跃行 −2。
  ///
  /// 先前把它夹进活跃行那档的区间，结果活跃行落到下限 14 时非活跃行也被
  /// 抬回 14，两档一样大，"当前行"的强调就消失了。下限必须是独立的一档。
  static const fullInactiveFont = LyricStyleRange(12, 28);
  static const fullLineHeight = LyricStyleRange(1.0, 2.2);

  double clampValue(double value) => value.clamp(min, max);
}

/// 字幕样式设置（持久化）。
class PlayerLyricSettingsProvider extends ChangeNotifier {
  static const _prefix = 'player_lyric_';

  PlayerLyricSettings _settings = const PlayerLyricSettings();

  /// 本次会话内用户是否显式改过任一项。
  ///
  /// 与 PreferencesProvider 同一类竞态（E-F03）：`_load()` 是异步的，
  /// 用户在它返回前就拨了滑杆，load 回来会把刚选的值覆盖成磁盘旧值，
  /// 表现成"设置了没生效"。
  bool _changedLocally = false;

  PlayerLyricSettings get settings => _settings;

  PlayerLyricSettingsProvider() {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_changedLocally) {
      debugPrint('[LyricStyle] 用户本次已改过样式，跳过 load 回写（防覆盖）');
      return;
    }
    _settings = PlayerLyricSettings(
      miniFontSize: prefs.getDouble('${_prefix}miniFontSize') ?? 11.0,
      miniLineHeight: prefs.getDouble('${_prefix}miniLineHeight') ?? 1.0,
      smallFontSize: prefs.getDouble('${_prefix}smallFontSize') ?? 14.0,
      smallLineHeight: prefs.getDouble('${_prefix}smallLineHeight') ?? 1.2,
      fullActiveFontSize:
          prefs.getDouble('${_prefix}fullActiveFontSize') ?? 18.0,
      fullInactiveFontSize:
          prefs.getDouble('${_prefix}fullInactiveFontSize') ?? 16.0,
      fullLineHeight: prefs.getDouble('${_prefix}fullLineHeight') ?? 1.5,
    );
    notifyListeners();
  }

  Future<void> _apply(
    PlayerLyricSettings Function(PlayerLyricSettings current) update,
    String key,
    double value,
  ) async {
    _changedLocally = true;
    _settings = update(_settings);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(key, value);
  }

  Future<void> setMiniFontSize(double v) => _apply(
        (s) => s.copyWith(miniFontSize: LyricStyleRange.miniFont.clampValue(v)),
        '${_prefix}miniFontSize',
        LyricStyleRange.miniFont.clampValue(v),
      );

  Future<void> setMiniLineHeight(double v) => _apply(
        (s) =>
            s.copyWith(miniLineHeight: LyricStyleRange.miniLineHeight.clampValue(v)),
        '${_prefix}miniLineHeight',
        LyricStyleRange.miniLineHeight.clampValue(v),
      );

  Future<void> setSmallFontSize(double v) => _apply(
        (s) => s.copyWith(smallFontSize: LyricStyleRange.smallFont.clampValue(v)),
        '${_prefix}smallFontSize',
        LyricStyleRange.smallFont.clampValue(v),
      );

  Future<void> setSmallLineHeight(double v) => _apply(
        (s) =>
            s.copyWith(smallLineHeight: LyricStyleRange.smallLineHeight.clampValue(v)),
        '${_prefix}smallLineHeight',
        LyricStyleRange.smallLineHeight.clampValue(v),
      );

  /// 全屏活跃行。非活跃行**跟随它上下移**而不是各自一个滑杆：
  /// 两档差 2sp 是这套设计的观感基础，让人分别调会出现非活跃比活跃还大，
  /// 歌词视图的活动行强调就没了。
  Future<void> setFullActiveFontSize(double v) {
    final clamped = LyricStyleRange.fullFont.clampValue(v);
    final inactive = LyricStyleRange.fullInactiveFont.clampValue(clamped - 2);
    return _apply(
      (s) => s.copyWith(
        fullActiveFontSize: clamped,
        fullInactiveFontSize: inactive,
      ),
      '${_prefix}fullActiveFontSize',
      clamped,
    );
  }

  Future<void> setFullLineHeight(double v) => _apply(
        (s) =>
            s.copyWith(fullLineHeight: LyricStyleRange.fullLineHeight.clampValue(v)),
        '${_prefix}fullLineHeight',
        LyricStyleRange.fullLineHeight.clampValue(v),
      );

  /// 恢复 kikoflu/PRD 默认值。
  Future<void> resetToDefaults() async {
    _changedLocally = true;
    _settings = const PlayerLyricSettings();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    for (final key in const [
      'miniFontSize', 'miniLineHeight', 'smallFontSize', 'smallLineHeight',
      'fullActiveFontSize', 'fullInactiveFontSize', 'fullLineHeight',
    ]) {
      await prefs.remove('$_prefix$key');
    }
  }
}
