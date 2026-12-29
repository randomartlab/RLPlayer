/// 主题模式枚举。
enum AppThemeMode {
  system, // 跟随系统
  light, // 浅色模式
  dark, // 深色模式
}

/// 颜色方案类型枚举（PRD §4.1：5 套手写 Scheme + 1 套动态取色）。
enum ColorSchemeType {
  oceanBlue, // 海洋蓝（默认，PRD 决策 9）
  forestGreen, // 森林绿
  sunsetOrange, // 日落橙
  lavenderPurple, // 薰衣草紫
  sakuraPink, // 樱花粉
  // ---- 2026-09-02 新增五款三方风格主题（凑满十款下拉）----
  inkBlack, // 墨玉黑（灰金暗调）
  roseGold, // 玫瑰金
  tealMint, // 青碧薄荷
  amberHoney, // 琥珀蜜黄
  deepSpace, // 深空紫夜
  dynamic, // 系统动态取色（Android 12+）
  // ---- v1.13.1 Telegram 风格强调色（只能追加在尾部，旧索引保持不变）----
  tgBlue, // #3390EC
  tgPurple, // #8774E1（夜间主题色）
  tgGreen, // #4CAF50
  tgOrange, // #FF9800
  tgRed, // #E53935
  tgPink, // #E17076
  tgTeal, // #009688
  tgAmber, // #FFC107
  tgIndigo, // #3F51B5
  tgDeepPurple, // #7C4DFF
  custom, // 自选强调色（存在 SharedPreferences 的 accent_light / accent_dark）
}

/// Telegram 风格强调色板：键是枚举，值是 0xAARRGGBB 颜色。
const Map<ColorSchemeType, int> tgAccentColors = {
  ColorSchemeType.tgBlue: 0xFF3390EC,
  ColorSchemeType.tgPurple: 0xFF8774E1,
  ColorSchemeType.tgGreen: 0xFF4CAF50,
  ColorSchemeType.tgOrange: 0xFFFF9800,
  ColorSchemeType.tgRed: 0xFFE53935,
  ColorSchemeType.tgPink: 0xFFE17076,
  ColorSchemeType.tgTeal: 0xFF009688,
  ColorSchemeType.tgAmber: 0xFFFFC107,
  ColorSchemeType.tgIndigo: 0xFF3F51B5,
  ColorSchemeType.tgDeepPurple: 0xFF7C4DFF,
};

/// 默认强调色（自选色未写入时的兜底）。
const int defaultAccentColor = 0xFF3390EC;

extension ColorSchemeTypeAccent on ColorSchemeType {
  /// 这套主题是否走「强调色 → 整组亮/暗色板」派生路径。
  bool get usesAccentPalette =>
      tgAccentColors.containsKey(this) || this == ColorSchemeType.custom;

  /// 预设强调色；classic/dynamic 返回 null，custom 返回默认兜底但由自定义值优先。
  int? get presetAccent => tgAccentColors[this];
}
