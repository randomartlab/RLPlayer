import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../providers/theme_mode.dart';
import 'ui_tokens.dart';

/// App-specific text roles that are not Material component defaults.
@immutable
class AppTypography extends ThemeExtension<AppTypography> {
  const AppTypography({
    required this.fileName,
    required this.currentFileName,
    required this.fileMetadata,
    required this.regularFileName,
    required this.regularCurrentFileName,
    required this.regularFileMetadata,
    required this.time,
    required this.timeSmall,
  });

  factory AppTypography.fromTextTheme(TextTheme text) {
    const tabular = [FontFeature.tabularFigures()];
    return AppTypography(
      fileName: text.bodyMedium!.copyWith(fontSize: 14, height: 1.3),
      currentFileName: text.titleSmall!.copyWith(fontSize: 14, height: 1.3),
      fileMetadata: text.bodySmall!.copyWith(
        fontSize: 11,
        height: 1.3,
        fontFeatures: tabular,
      ),
      // The online tree retains its original regular row metrics.
      regularFileName: text.bodyMedium!.copyWith(fontSize: 14, height: 1.4),
      regularCurrentFileName: text.titleSmall!.copyWith(
        fontSize: 14,
        height: 1.4,
      ),
      regularFileMetadata: text.bodySmall!.copyWith(
        fontSize: 12,
        height: 1.4,
        fontFeatures: tabular,
      ),
      time: text.bodyMedium!.copyWith(fontFeatures: tabular),
      timeSmall: text.bodySmall!.copyWith(fontFeatures: tabular),
    );
  }

  final TextStyle fileName, currentFileName, fileMetadata;
  final TextStyle regularFileName, regularCurrentFileName, regularFileMetadata;
  final TextStyle time, timeSmall;

  static AppTypography of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppTypography>() ??
        AppTypography.fromTextTheme(theme.textTheme);
  }

  @override
  AppTypography copyWith({
    TextStyle? fileName,
    TextStyle? currentFileName,
    TextStyle? fileMetadata,
    TextStyle? regularFileName,
    TextStyle? regularCurrentFileName,
    TextStyle? regularFileMetadata,
    TextStyle? time,
    TextStyle? timeSmall,
  }) => AppTypography(
    fileName: fileName ?? this.fileName,
    currentFileName: currentFileName ?? this.currentFileName,
    fileMetadata: fileMetadata ?? this.fileMetadata,
    regularFileName: regularFileName ?? this.regularFileName,
    regularCurrentFileName:
        regularCurrentFileName ?? this.regularCurrentFileName,
    regularFileMetadata: regularFileMetadata ?? this.regularFileMetadata,
    time: time ?? this.time,
    timeSmall: timeSmall ?? this.timeSmall,
  );

  @override
  AppTypography lerp(covariant AppTypography? other, double t) {
    if (other == null) return this;
    return AppTypography(
      fileName: TextStyle.lerp(fileName, other.fileName, t)!,
      currentFileName: TextStyle.lerp(
        currentFileName,
        other.currentFileName,
        t,
      )!,
      fileMetadata: TextStyle.lerp(fileMetadata, other.fileMetadata, t)!,
      regularFileName: TextStyle.lerp(
        regularFileName,
        other.regularFileName,
        t,
      )!,
      regularCurrentFileName: TextStyle.lerp(
        regularCurrentFileName,
        other.regularCurrentFileName,
        t,
      )!,
      regularFileMetadata: TextStyle.lerp(
        regularFileMetadata,
        other.regularFileMetadata,
        t,
      )!,
      time: TextStyle.lerp(time, other.time, t)!,
      timeSmall: TextStyle.lerp(timeSmall, other.timeSmall, t)!,
    );
  }
}

/// Shared Material component themes; keep the platform font and CJK fallback.
class AppTheme {
  static const _pageTransitionsTheme = PageTransitionsTheme();

  static const _lightSurface = Color(0xFFF7F9FB);
  static const _lightText = Color(0xFF172A36);
  static const _darkSurface = Color(0xFF10171C);
  static const _darkText = Color(0xFFEAF0F5);

  /// [accent] 不为空时按强调色派生整套亮色板（Telegram 风格）；
  /// 为空时走原路径：dynamic 用系统色，其余用经典预设。
  static ThemeData lightTheme(
    ColorScheme? lightDynamic, [
    ColorSchemeType? themeType,
    int? accent,
  ]) {
    final type = themeType ?? ColorSchemeType.oceanBlue;
    final ColorScheme colorScheme = accent != null
        ? buildAccentScheme(accent, Brightness.light)
        : (lightDynamic ?? getColorScheme(type, false));

    return _buildTheme(colorScheme);
  }

  static ThemeData darkTheme(
    ColorScheme? darkDynamic, [
    ColorSchemeType? themeType,
    int? accent,
  ]) {
    final type = themeType ?? ColorSchemeType.oceanBlue;
    final ColorScheme colorScheme = accent != null
        ? buildAccentScheme(accent, Brightness.dark)
        : (darkDynamic ?? getColorScheme(type, true));

    return _buildTheme(colorScheme);
  }

  // ========== Telegram 风格：强调色 → 整组亮/暗色板 ==========

  static const Color _tgLightSurface = Color(0xFFFFFFFF);
  static const Color _tgLightText = Color(0xFF0F1419);
  static const Color _tgDarkSurface = Color(0xFF212121);
  static const Color _tgDarkText = Color(0xFFE7E9EA);

  static Color _mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;

  /// 在深墨字与白字里选与底色对比度更高的一个（黄/浅蓝底自动配深字）。
  static Color _onColor(Color background) {
    final lum = background.computeLuminance();
    final withWhite = 1.05 / (lum + 0.05);
    final withBlack = (lum + 0.05) / 0.05;
    return withWhite >= withBlack ? const Color(0xFFFFFFFF) : Colors.black;
  }

  static Color _shiftHue(Color c, double degrees) {
    final hsl = HSLColor.fromColor(c);
    return hsl.withHue((hsl.hue + degrees) % 360).toColor();
  }

  /// 由强调色派生完整 ColorScheme：主色/容器色用 HSL 调明度派生，
  /// 中性面按 Telegram 风格固定（亮色白底、暗色 #212121 灰底）。
  static double _contrastRatio(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// 把颜色向黑/白逐步调整，直到在 [backgrounds] 上都达到 [minRatio] 对比度。
  /// 固定色板里的浅黄/亮紫在白底上做图标不足 3:1，这里自动压暗（暗色则提亮）。
  static Color _readableOnAll(
    Color color,
    List<Color> backgrounds,
    double minRatio,
  ) {
    bool ok(Color c) =>
        backgrounds.every((bg) => _contrastRatio(c, bg) >= minRatio);
    if (ok(color)) return color;
    final bgLum = backgrounds.first.computeLuminance();
    final target = bgLum > 0.4 ? Colors.black : Colors.white;
    for (var t = 0.05; t <= 1.0; t += 0.05) {
      final mixed = Color.lerp(color, target, t)!;
      if (ok(mixed)) return mixed;
    }
    return target;
  }

  static Color _readableOn(Color color, Color background, double minRatio) =>
      _readableOnAll(color, [background], minRatio);

  /// 由强调色派生完整 ColorScheme：主色/容器色用 HSL 调明度派生，
  /// 中性面按 Telegram 风格固定（亮色白底、暗色 #212121 灰底）。
  /// 所有前景色都经过对比度校正：正文/按钮 ≥4.5:1，图标/描边 ≥3:1。
  static ColorScheme buildAccentScheme(int accentArgb, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final base = dark ? _oceanBlueDark : _oceanBlueLight;
    final surface = dark ? _tgDarkSurface : _tgLightSurface;
    final surfaceLow = dark ? const Color(0xFF1E1E1E) : const Color(0xFFF5F6F8);
    final surfaceHigh = dark ? const Color(0xFF2C2C2C) : const Color(0xFFE7EAEE);
    final accent = _readableOn(Color(accentArgb), surface, 3.0);
    final onSurface = dark ? _tgDarkText : _tgLightText;
    final onSurfaceVariant = _readableOnAll(
      dark ? const Color(0xFFA9B0B5) : const Color(0xFF5F6368),
      [surface, surfaceLow, surfaceHigh],
      4.5,
    );
    final tertiaryRaw = _shiftHue(accent, 40);
    final tertiary = _readableOn(
      dark ? _mix(tertiaryRaw, Colors.white, 0.45) : tertiaryRaw,
      surface,
      3.0,
    );
    final secondaryRaw = dark
        ? _mix(accent, Colors.white, 0.55)
        : _mix(accent, const Color(0xFF5F6368), 0.35);
    final secondary = _readableOn(secondaryRaw, surface, 3.0);
    final error = _readableOn(
      dark ? const Color(0xFFF2B8B5) : const Color(0xFFBA1A1A),
      surface,
      4.5,
    );
    Color container(Color c) => dark
        ? _mix(c, _tgDarkSurface, 0.58)
        : _mix(c, Colors.white, 0.82);
    final primaryContainer = container(accent);
    final secondaryContainer = dark
        ? _mix(accent, _tgDarkSurface, 0.62)
        : _mix(accent, Colors.white, 0.88);
    final tertiaryContainer = dark
        ? _mix(tertiary, _tgDarkSurface, 0.6)
        : _mix(tertiary, Colors.white, 0.85);
    final errorContainer = dark
        ? const Color(0xFF8C1D18)
        : const Color(0xFFFFDAD6);
    final onError = _readableOn(
      dark ? const Color(0xFF601410) : Colors.white,
      error,
      4.5,
    );
    final onPrimary = _onColor(accent);
    final onSecondary = _onColor(secondary);
    final onTertiary = _onColor(tertiary);
    final inverseSurface = dark ? _tgDarkText : const Color(0xFF2F3033);

    return base.copyWith(
      brightness: brightness,
      primary: accent,
      onPrimary: _readableOn(onPrimary, accent, 4.5),
      primaryContainer: primaryContainer,
      onPrimaryContainer: _readableOn(
        dark
            ? _mix(accent, Colors.white, 0.72)
            : _mix(accent, Colors.black, 0.55),
        primaryContainer,
        4.5,
      ),
      secondary: secondary,
      onSecondary: _readableOn(onSecondary, secondary, 4.5),
      secondaryContainer: secondaryContainer,
      onSecondaryContainer: _readableOn(
        dark ? _mix(accent, Colors.white, 0.8) : _mix(accent, Colors.black, 0.55),
        secondaryContainer,
        4.5,
      ),
      tertiary: tertiary,
      onTertiary: _readableOn(onTertiary, tertiary, 4.5),
      tertiaryContainer: tertiaryContainer,
      onTertiaryContainer: _readableOn(
        dark
            ? _mix(tertiary, Colors.white, 0.78)
            : _mix(tertiary, Colors.black, 0.55),
        tertiaryContainer,
        4.5,
      ),
      error: error,
      onError: onError,
      errorContainer: errorContainer,
      onErrorContainer: _readableOn(
        dark ? const Color(0xFFF9DEDC) : const Color(0xFF7A1A14),
        errorContainer,
        4.5,
      ),
      surface: surface,
      surfaceDim: dark ? const Color(0xFF1A1A1A) : const Color(0xFFE3E5E8),
      surfaceBright: dark ? const Color(0xFF373737) : Colors.white,
      surfaceContainerLowest: dark
          ? const Color(0xFF1A1A1A)
          : const Color(0xFFFFFFFF),
      surfaceContainerLow: surfaceLow,
      surfaceContainer: dark
          ? const Color(0xFF181818)
          : const Color(0xFFEFF1F4),
      surfaceContainerHigh: surfaceHigh,
      surfaceContainerHighest: dark
          ? const Color(0xFF373737)
          : const Color(0xFFE1E5EA),
      onSurface: onSurface,
      onSurfaceVariant: onSurfaceVariant,
      outline: _readableOn(
        dark ? const Color(0xFF8B9197) : const Color(0xFF6B7280),
        surfaceHigh,
        3.0,
      ),
      outlineVariant: dark
          ? const Color(0xFF3A3F45)
          : const Color(0xFFE1E4E8),
      inverseSurface: inverseSurface,
      onInverseSurface: dark ? const Color(0xFF212121) : const Color(0xFFF1F1F1),
      inversePrimary: dark
          ? _mix(accent, Colors.black, 0.4)
          : _mix(accent, Colors.white, 0.7),
      shadow: Colors.black,
      scrim: Colors.black,
      surfaceTint: accent,
    );
  }

  static ThemeData _buildTheme(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: scheme.brightness,
    );
    final platform = base.textTheme;
    final text = platform.copyWith(
      headlineMedium: platform.headlineMedium!.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.7,
        height: 1.2,
        color: scheme.onSurface,
      ),
      headlineSmall: platform.headlineSmall!.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        height: 1.25,
        color: scheme.onSurface,
      ),
      titleLarge: platform.titleLarge!.copyWith(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        height: 1.35,
        color: scheme.onSurface,
      ),
      titleMedium: platform.titleMedium!.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        height: 1.4,
        color: scheme.onSurface,
      ),
      titleSmall: platform.titleSmall!.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.4,
        color: scheme.onSurface,
      ),
      bodyLarge: platform.bodyLarge!.copyWith(
        fontSize: 16,
        height: 1.5,
        color: scheme.onSurface,
      ),
      bodyMedium: platform.bodyMedium!.copyWith(
        fontSize: 14,
        height: 1.5,
        color: scheme.onSurface,
      ),
      bodySmall: platform.bodySmall!.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.5,
        color: scheme.onSurfaceVariant,
      ),
      labelLarge: platform.labelLarge!.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        height: 1.2,
        color: scheme.onSurface,
      ),
      labelMedium: platform.labelMedium!.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: scheme.onSurfaceVariant,
      ),
      labelSmall: platform.labelSmall!.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        color: scheme.onSurfaceVariant,
      ),
    );
    const listShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(UiRadii.list)),
    );
    const tagShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(UiRadii.tag)),
    );
    const pillShape = StadiumBorder();
    const inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(UiRadii.control)),
    );
    const controlSize = Size.square(UiControlSize.standard);
    return base.copyWith(
      textTheme: text,
      extensions: [AppTypography.fromTextTheme(text)],
      scaffoldBackgroundColor: scheme.surface,
      pageTransitionsTheme: _pageTransitionsTheme,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        titleSpacing: UiSpacing.large,
        toolbarHeight: 64,
        titleTextStyle: text.headlineSmall,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        systemOverlayStyle: dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        margin: EdgeInsets.zero,
        shape: listShape,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      iconTheme: IconThemeData(size: 22, color: scheme.onSurfaceVariant),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: controlSize,
          iconSize: 22,
          foregroundColor: scheme.onSurfaceVariant,
          shape: listShape,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: controlSize,
          shape: pillShape,
          padding: const EdgeInsets.symmetric(
            horizontal: UiSpacing.large,
            vertical: UiSpacing.medium,
          ),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: controlSize,
          shape: pillShape,
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: controlSize,
          shape: pillShape,
          textStyle: text.labelLarge,
        ),
      ),
      chipTheme: ChipThemeData(
        side: BorderSide.none,
        shape: tagShape,
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.primaryContainer,
        disabledColor: scheme.surfaceContainerLow,
        labelStyle: text.labelMedium?.copyWith(
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
        ),
        showCheckmark: false,
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.small,
          vertical: UiSpacing.xSmall,
        ),
        labelPadding: const EdgeInsets.symmetric(horizontal: UiSpacing.xSmall),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.large,
          vertical: UiSpacing.large,
        ),
        hintStyle: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        border: inputBorder,
        enabledBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: scheme.outline),
        ),
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        elevation: 0,
        indicatorColor: scheme.primaryContainer,
        indicatorShape: pillShape,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 23,
            color: states.contains(WidgetState.selected)
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => text.labelSmall!.copyWith(
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        indicatorColor: scheme.primaryContainer,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: text.titleSmall,
        unselectedLabelStyle: text.titleSmall?.copyWith(
          fontWeight: FontWeight.w400,
        ),
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(color: scheme.primary, width: 3),
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: const WidgetStatePropertyAll(BorderSide.none),
          shape: const WidgetStatePropertyAll(pillShape),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? scheme.primaryContainer
                : scheme.surfaceContainerLow,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
          textStyle: WidgetStatePropertyAll(text.labelLarge),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(
              horizontal: UiSpacing.large,
              vertical: UiSpacing.medium,
            ),
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        modalBarrierColor: scheme.scrim.withValues(alpha: 0.4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(UiRadii.sheetTop),
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.large,
          vertical: UiSpacing.xSmall,
        ),
        iconColor: scheme.onSurfaceVariant,
        titleTextStyle: text.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
        subtitleTextStyle: text.bodySmall,
        shape: listShape,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: listShape,
        textStyle: text.bodyMedium,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyMedium,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(UiRadii.sheetTop)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: listShape,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: text.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.outlineVariant,
        thumbColor: scheme.primary,
      ),
    );
  }

  /// 根据主题类型获取对应的颜色方案；动态取色传入 dynamic scheme，
  /// 由调用方（main.dart 的 dynamic_color）解析，此处给出海洋蓝后备。
  static ColorScheme getColorScheme(
    ColorSchemeType type,
    bool isDark, {
    int? customAccent,
  }) {
    if (type.usesAccentPalette) {
      final accent =
          customAccent ?? type.presetAccent ?? defaultAccentColor;
      return buildAccentScheme(
        accent,
        isDark ? Brightness.dark : Brightness.light,
      );
    }
    return _withPresetNeutrals(_preset(type, isDark));
  }

  // The shared neutrals belong to presets only; never send a system scheme here.
  static ColorScheme _withPresetNeutrals(ColorScheme preset) {
    final isDark = preset.brightness == Brightness.dark;
    return preset.copyWith(
      surface: isDark ? _darkSurface : _lightSurface,
      surfaceDim: isDark ? const Color(0xFF0D1318) : const Color(0xFFE2E8ED),
      surfaceBright: isDark ? const Color(0xFF303B43) : Colors.white,
      surfaceContainerLowest: isDark ? const Color(0xFF0B1115) : Colors.white,
      surfaceContainerLow: isDark
          ? const Color(0xFF172127)
          : const Color(0xFFF0F4F7),
      surfaceContainer: isDark
          ? const Color(0xFF1D282F)
          : const Color(0xFFEBF0F4),
      surfaceContainerHigh: isDark
          ? const Color(0xFF253139)
          : const Color(0xFFE5ECF1),
      surfaceContainerHighest: isDark
          ? const Color(0xFF303C45)
          : const Color(0xFFDCE5EC),
      onSurface: isDark ? _darkText : _lightText,
      onSurfaceVariant: isDark
          ? const Color(0xFFAAB9C4)
          : const Color(0xFF596B79),
      outline: isDark ? const Color(0xFF8396A3) : const Color(0xFF647886),
      outlineVariant: isDark
          ? const Color(0xFF364650)
          : const Color(0xFFDDE5EB),
      inverseSurface: isDark ? _lightText : _darkText,
      onInverseSurface: isDark ? _darkText : _lightText,
    );
  }

  static ColorScheme _preset(ColorSchemeType type, bool isDark) {
    switch (type) {
      case ColorSchemeType.oceanBlue:
        return isDark ? _oceanBlueDark : _oceanBlueLight;
      case ColorSchemeType.forestGreen:
        return isDark ? _forestGreenDark : _forestGreenLight;
      case ColorSchemeType.sunsetOrange:
        return isDark ? _sunsetOrangeDark : _sunsetOrangeLight;
      case ColorSchemeType.lavenderPurple:
        return isDark ? _lavenderPurpleDark : _lavenderPurpleLight;
      case ColorSchemeType.sakuraPink:
        return isDark ? _sakuraPinkDark : _sakuraPinkLight;
      case ColorSchemeType.inkBlack:
        return isDark ? _inkBlackDark : _inkBlackLight;
      case ColorSchemeType.roseGold:
        return isDark ? _roseGoldDark : _roseGoldLight;
      case ColorSchemeType.tealMint:
        return isDark ? _tealMintDark : _tealMintLight;
      case ColorSchemeType.amberHoney:
        return isDark ? _amberHoneyDark : _amberHoneyLight;
      case ColorSchemeType.deepSpace:
        return isDark ? _deepSpaceDark : _deepSpaceLight;
      case ColorSchemeType.dynamic:
        return isDark ? _oceanBlueDark : _oceanBlueLight; // 动态主题的后备方案
      case ColorSchemeType.tgBlue:
      case ColorSchemeType.tgPurple:
      case ColorSchemeType.tgGreen:
      case ColorSchemeType.tgOrange:
      case ColorSchemeType.tgRed:
      case ColorSchemeType.tgPink:
      case ColorSchemeType.tgTeal:
      case ColorSchemeType.tgAmber:
      case ColorSchemeType.tgIndigo:
      case ColorSchemeType.tgDeepPurple:
      case ColorSchemeType.custom:
        // 走 getColorScheme 的强调色派生分支，不会到这里。
        return isDark ? _oceanBlueDark : _oceanBlueLight;
    }
  }

  // ========== 海洋蓝主题（默认） ==========
  static const _oceanBlueLight = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF146683),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFBFE9FF),
    onPrimaryContainer: Color(0xFF001F2A),
    secondary: Color(0xFF4D616C),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFD0E6F2),
    onSecondaryContainer: Color(0xFF081E27),
    tertiary: Color(0xFF5E5B7D),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFE4DFFF),
    onTertiaryContainer: Color(0xFF1A1836),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: Color(0xFFFAFCFF),
    onSurface: Color(0xFF171C1F),
    onSurfaceVariant: Color(0xFF40484C),
  );

  static const _oceanBlueDark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF8CCFF0),
    onPrimary: Color(0xFF003547),
    primaryContainer: Color(0xFF004D65),
    onPrimaryContainer: Color(0xFFBFE9FF),
    secondary: Color(0xFFB4CAD6),
    onSecondary: Color(0xFF1F333D),
    secondaryContainer: Color(0xFF364954),
    onSecondaryContainer: Color(0xFFD0E6F2),
    tertiary: Color(0xFFC7C2EA),
    onTertiary: Color(0xFF2F2D4C),
    tertiaryContainer: Color(0xFF464364),
    onTertiaryContainer: Color(0xFFE4DFFF),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFB4AB),
    surface: Color(0xFF0F1417),
    onSurface: Color(0xFFDFE3E7),
    onSurfaceVariant: Color(0xFFC0C8CD),
  );

  // ========== 森林绿主题 ==========
  static const _forestGreenLight = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF3A6F41),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFBBF6BD),
    onPrimaryContainer: Color(0xFF00210A),
    secondary: Color(0xFF52634F),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFD5E8CF),
    onSecondaryContainer: Color(0xFF101F10),
    tertiary: Color(0xFF38656A),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFBCEBF0),
    onTertiaryContainer: Color(0xFF002023),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: Color(0xFFFFFBFF),
    onSurface: Color(0xFF1A1C19),
    onSurfaceVariant: Color(0xFF424940),
  );

  static const _forestGreenDark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFA0D9A3),
    onPrimary: Color(0xFF0A3917),
    primaryContainer: Color(0xFF22522A),
    onPrimaryContainer: Color(0xFFBBF6BD),
    secondary: Color(0xFFB9CCB4),
    onSecondary: Color(0xFF243423),
    secondaryContainer: Color(0xFF3A4B38),
    onSecondaryContainer: Color(0xFFD5E8CF),
    tertiary: Color(0xFFA0CFD4),
    onTertiary: Color(0xFF00363B),
    tertiaryContainer: Color(0xFF1F4D52),
    onTertiaryContainer: Color(0xFFBCEBF0),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFB4AB),
    surface: Color(0xFF1A1C19),
    onSurface: Color(0xFFE1E3DF),
    onSurfaceVariant: Color(0xFFC1C9BF),
  );

  // ========== 日落橙主题 ==========
  static const _sunsetOrangeLight = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF904D00),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFFFDCC2),
    onPrimaryContainer: Color(0xFF2E1500),
    secondary: Color(0xFF735A48),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFFFDCC2),
    onSecondaryContainer: Color(0xFF2A150A),
    tertiary: Color(0xFF5D5F2E),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFE2E4A6),
    onTertiaryContainer: Color(0xFF1A1C00),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: Color(0xFFFFFBFF),
    onSurface: Color(0xFF201B16),
    onSurfaceVariant: Color(0xFF50453A),
  );

  static const _sunsetOrangeDark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFFFB871),
    onPrimary: Color(0xFF4D2700),
    primaryContainer: Color(0xFF6E3900),
    onPrimaryContainer: Color(0xFFFFDCC2),
    secondary: Color(0xFFE3C1A8),
    onSecondary: Color(0xFF42291C),
    secondaryContainer: Color(0xFF5A3F31),
    onSecondaryContainer: Color(0xFFFFDCC2),
    tertiary: Color(0xFFC6C88C),
    onTertiary: Color(0xFF2F3104),
    tertiaryContainer: Color(0xFF454819),
    onTertiaryContainer: Color(0xFFE2E4A6),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFB4AB),
    surface: Color(0xFF18130E),
    onSurface: Color(0xFFEDE0D8),
    onSurfaceVariant: Color(0xFFD3C4B8),
  );

  // ========== 薰衣草紫主题 ==========
  static const _lavenderPurpleLight = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF6750A4),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFE9DDFF),
    onPrimaryContainer: Color(0xFF22005D),
    secondary: Color(0xFF625B71),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFE8DEF8),
    onSecondaryContainer: Color(0xFF1E192B),
    tertiary: Color(0xFF7E5260),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFFFD9E3),
    onTertiaryContainer: Color(0xFF31101D),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: Color(0xFFFFFBFF),
    onSurface: Color(0xFF1C1B1E),
    onSurfaceVariant: Color(0xFF49454E),
  );

  static const _lavenderPurpleDark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFCFBCFF),
    onPrimary: Color(0xFF381E72),
    primaryContainer: Color(0xFF4F378A),
    onPrimaryContainer: Color(0xFFE9DDFF),
    secondary: Color(0xFFCCC2DC),
    onSecondary: Color(0xFF332D41),
    secondaryContainer: Color(0xFF4A4458),
    onSecondaryContainer: Color(0xFFE8DEF8),
    tertiary: Color(0xFFEFB8C8),
    onTertiary: Color(0xFF4A2532),
    tertiaryContainer: Color(0xFF633B48),
    onTertiaryContainer: Color(0xFFFFD9E3),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFB4AB),
    surface: Color(0xFF141218),
    onSurface: Color(0xFFE6E1E6),
    onSurfaceVariant: Color(0xFFCAC4CF),
  );

  // ========== 樱花粉主题 ==========
  static const _sakuraPinkLight = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFFB4276E),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFFFD8E8),
    onPrimaryContainer: Color(0xFF3E0025),
    secondary: Color(0xFF73565E),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFFFD8E1),
    onSecondaryContainer: Color(0xFF2A151C),
    tertiary: Color(0xFF7C5635),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFFFDCC1),
    onTertiaryContainer: Color(0xFF2E1500),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: Color(0xFFFFFBFF),
    onSurface: Color(0xFF201A1B),
    onSurfaceVariant: Color(0xFF514347),
  );

  static const _sakuraPinkDark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFFFB0CB),
    onPrimary: Color(0xFF64003E),
    primaryContainer: Color(0xFF8E0056),
    onPrimaryContainer: Color(0xFFFFD8E8),
    secondary: Color(0xFFE3BDC6),
    onSecondary: Color(0xFF422930),
    secondaryContainer: Color(0xFF5A3F47),
    onSecondaryContainer: Color(0xFFFFD8E1),
    tertiary: Color(0xFFEDBD94),
    onTertiary: Color(0xFF48290C),
    tertiaryContainer: Color(0xFF623F20),
    onTertiaryContainer: Color(0xFFFFDCC1),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFB4AB),
    surface: Color(0xFF1A1A1A),
    onSurface: Color(0xFFEBE0E1),
    onSurfaceVariant: Color(0xFFD5C2C6),
  );
}

// ---- 2026-09-02 新增五款主题 ----
const _inkBlackLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF4A4A52),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFE2E2EA),
  onPrimaryContainer: Color(0xFF16161C),
  secondary: Color(0xFF8E8577),
  onSecondary: Color(0xFF16161C),
  secondaryContainer: Color(0xFFE0DAC9),
  onSecondaryContainer: Color(0xFF2A2620),
  tertiary: Color(0xFFB08A5A),
  onTertiary: Color(0xFF16161C),
  tertiaryContainer: Color(0xFFFFDCBA),
  onTertiaryContainer: Color(0xFF291800),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFFCF8F8),
  onSurface: Color(0xFF1C1B1E),
  surfaceContainerHighest: Color(0xFFE5E1E5),
  onSurfaceVariant: Color(0xFF47464F),
  outline: Color(0xFF77767F),
);

const _inkBlackDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFC7C4D0),
  onPrimary: Color(0xFF2F2F37),
  primaryContainer: Color(0xFF46464E),
  onPrimaryContainer: Color(0xFFE2E2EA),
  secondary: Color(0xFFC5BFAE),
  onSecondary: Color(0xFF2D2A22),
  secondaryContainer: Color(0xFF434036),
  onSecondaryContainer: Color(0xFFE0DAC9),
  tertiary: Color(0xFFFFD59E),
  onTertiary: Color(0xFF272700),
  tertiaryContainer: Color(0xFF3F2E00),
  onTertiaryContainer: Color(0xFFFFDCBA),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF141316),
  onSurface: Color(0xFFE5E1E5),
  surfaceContainerHighest: Color(0xFF47464F),
  onSurfaceVariant: Color(0xFFC8C5D0),
  outline: Color(0xFF928F9A),
);

const _roseGoldLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF9C4346),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFFFDAD8),
  onPrimaryContainer: Color(0xFF400008),
  secondary: Color(0xFF775654),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFFFDAD8),
  onSecondaryContainer: Color(0xFF2C1514),
  tertiary: Color(0xFF715C2E),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFCDFA6),
  onTertiaryContainer: Color(0xFF261A00),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFFFF8F7),
  onSurface: Color(0xFF221919),
  surfaceContainerHighest: Color(0xFFF5EDEC),
  onSurfaceVariant: Color(0xFF534342),
  outline: Color(0xFF857371),
);

const _roseGoldDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFFFB3B1),
  onPrimary: Color(0xFF5F1519),
  primaryContainer: Color(0xFF7E2C2F),
  onPrimaryContainer: Color(0xFFFFDAD8),
  secondary: Color(0xFFE7BBB8),
  onSecondary: Color(0xFF442927),
  secondaryContainer: Color(0xFF5D3F3D),
  onSecondaryContainer: Color(0xFFFFDAD8),
  tertiary: Color(0xFFDFC38C),
  onTertiary: Color(0xFF3E2E04),
  tertiaryContainer: Color(0xFF584419),
  onTertiaryContainer: Color(0xFFFCDFA6),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF1A1111),
  onSurface: Color(0xFFF0DEDD),
  surfaceContainerHighest: Color(0xFF534342),
  onSurfaceVariant: Color(0xFFD8C2C0),
  outline: Color(0xFFA08C8A),
);

const _tealMintLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF00696D),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFF9CF0F4),
  onPrimaryContainer: Color(0xFF002022),
  secondary: Color(0xFF4A6365),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFCCE8EA),
  onSecondaryContainer: Color(0xFF051F21),
  tertiary: Color(0xFF4B607C),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFD3E4FF),
  onTertiaryContainer: Color(0xFF041C35),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFF5FAFA),
  onSurface: Color(0xFF171D1D),
  surfaceContainerHighest: Color(0xFFDAE4E5),
  onSurfaceVariant: Color(0xFF3F4949),
  outline: Color(0xFF6F797A),
);

const _tealMintDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF80D4D8),
  onPrimary: Color(0xFF003739),
  primaryContainer: Color(0xFF004F52),
  onPrimaryContainer: Color(0xFF9CF0F4),
  secondary: Color(0xFFB0CCCE),
  onSecondary: Color(0xFF1C3436),
  secondaryContainer: Color(0xFF334B4D),
  onSecondaryContainer: Color(0xFFCCE8EA),
  tertiary: Color(0xFFB1C8E8),
  onTertiary: Color(0xFF1A314B),
  tertiaryContainer: Color(0xFF324863),
  onTertiaryContainer: Color(0xFFD3E4FF),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF0E1415),
  onSurface: Color(0xFFDAE4E5),
  surfaceContainerHighest: Color(0xFF3F4949),
  onSurfaceVariant: Color(0xFFBEC8C9),
  outline: Color(0xFF889394),
);

const _amberHoneyLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF815512),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFFFDDB6),
  onPrimaryContainer: Color(0xFF291800),
  secondary: Color(0xFF6E5C40),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFF7DFBB),
  onSecondaryContainer: Color(0xFF251A04),
  tertiary: Color(0xFF4E6547),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFD0E9C6),
  onTertiaryContainer: Color(0xFF0C2007),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFFFF8F4),
  onSurface: Color(0xFF1F1B16),
  surfaceContainerHighest: Color(0xFFF2E9E0),
  onSurfaceVariant: Color(0xFF4D4639),
  outline: Color(0xFF7F7668),
);

const _amberHoneyDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFF8BD6F),
  onPrimary: Color(0xFF442B00),
  primaryContainer: Color(0xFF624000),
  onPrimaryContainer: Color(0xFFFFDDB6),
  secondary: Color(0xFFDAC3A0),
  onSecondary: Color(0xFF3C2E15),
  secondaryContainer: Color(0xFF54442A),
  onSecondaryContainer: Color(0xFFF7DFBB),
  tertiary: Color(0xFFB4CCAB),
  onTertiary: Color(0xFF203619),
  tertiaryContainer: Color(0xFF364D2F),
  onTertiaryContainer: Color(0xFFD0E9C6),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF17130D),
  onSurface: Color(0xFFF2E9E0),
  surfaceContainerHighest: Color(0xFF4D4639),
  onSurfaceVariant: Color(0xFFD0C5B4),
  outline: Color(0xFF99907E),
);

const _deepSpaceLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF5B4BC1),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFE5DEFF),
  onPrimaryContainer: Color(0xFF170064),
  secondary: Color(0xFF5E5C71),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFE4E0F0),
  onSecondaryContainer: Color(0xFF1B1A2C),
  tertiary: Color(0xFF7A5367),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFFD8EC),
  onTertiaryContainer: Color(0xFF301122),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFFCF8FF),
  onSurface: Color(0xFF1C1B22),
  surfaceContainerHighest: Color(0xFFE6E1EC),
  onSurfaceVariant: Color(0xFF48464F),
  outline: Color(0xFF78767F),
);

const _deepSpaceDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFC6BEFF),
  onPrimary: Color(0xFF2D1B98),
  primaryContainer: Color(0xFF4434B0),
  onPrimaryContainer: Color(0xFFE5DEFF),
  secondary: Color(0xFFC8C4DB),
  onSecondary: Color(0xFF302F41),
  secondaryContainer: Color(0xFF464559),
  onSecondaryContainer: Color(0xFFE4E0F0),
  tertiary: Color(0xFFEAB9D1),
  onTertiary: Color(0xFF46263B),
  tertiaryContainer: Color(0xFF5F3C52),
  onTertiaryContainer: Color(0xFFFFD8EC),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF131318),
  onSurface: Color(0xFFE6E1EC),
  surfaceContainerHighest: Color(0xFF48464F),
  onSurfaceVariant: Color(0xFFC9C5D0),
  outline: Color(0xFF938F9A),
);
