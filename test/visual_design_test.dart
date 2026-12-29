import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/providers/theme_mode.dart';
import 'package:kiko_local/src/widgets/library_visuals.dart';
import 'package:kiko_local/src/widgets/work_file_row.dart';
import 'package:kiko_local/src/screens/subtitle_preview_screen.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
}

List<Color> _neutralRoles(ColorScheme s) => [
  s.surface,
  s.surfaceDim,
  s.surfaceBright,
  s.surfaceContainerLowest,
  s.surfaceContainerLow,
  s.surfaceContainer,
  s.surfaceContainerHigh,
  s.surfaceContainerHighest,
  s.onSurface,
  s.onSurfaceVariant,
  s.outline,
  s.outlineVariant,
];

void _expectReadable(ColorScheme s, String reason) {
  for (final (fg, bg, role) in [
    (s.onSurface, s.surface, 'body'),
    (s.onSurfaceVariant, s.surfaceContainerLow, 'group supporting'),
    (s.onSurfaceVariant, s.surfaceContainerHigh, 'modal supporting'),
    (s.onPrimary, s.primary, 'primary'),
    (s.onPrimaryContainer, s.primaryContainer, 'primary container'),
    (s.onSecondary, s.secondary, 'secondary'),
    (s.onSecondaryContainer, s.secondaryContainer, 'secondary container'),
    (s.onTertiary, s.tertiary, 'tertiary'),
    (s.onTertiaryContainer, s.tertiaryContainer, 'tertiary container'),
    (s.onError, s.error, 'error'),
    (s.onErrorContainer, s.errorContainer, 'error container'),
  ]) {
    expect(
      contrast(fg, bg),
      greaterThanOrEqualTo(4.5),
      reason: '$reason $role',
    );
  }
  for (final (fg, bg, role) in [
    (s.primary, s.surface, 'accent icon'),
    (s.outline, s.surfaceContainerHigh, 'control boundary'),
  ]) {
    expect(contrast(fg, bg), greaterThanOrEqualTo(3), reason: '$reason $role');
  }
}

Widget _largeText(BuildContext context, Widget? child) => MediaQuery(
  data: MediaQuery.of(
    context,
  ).copyWith(textScaler: const TextScaler.linear(2), disableAnimations: true),
  child: child!,
);

RenderParagraph _paragraph(WidgetTester tester, String value) =>
    tester.renderObject(
      find.descendant(of: find.text(value), matching: find.byType(RichText)),
    );

void main() {
  testWidgets(
    'each preset renders readable play and selected-file color pairs',
    (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const primaryPairs = [
        // Light primary/container/on-container, then dark.
        [0x146683, 0xBFE9FF, 0x001F2A, 0x8CCFF0, 0x004D65, 0xBFE9FF],
        [0x3A6F41, 0xBBF6BD, 0x00210A, 0xA0D9A3, 0x22522A, 0xBBF6BD],
        [0x904D00, 0xFFDCC2, 0x2E1500, 0xFFB871, 0x6E3900, 0xFFDCC2],
        [0x6750A4, 0xE9DDFF, 0x22005D, 0xCFBCFF, 0x4F378A, 0xE9DDFF],
        [0xB4276E, 0xFFD8E8, 0x3E0025, 0xFFB0CB, 0x8E0056, 0xFFD8E8],
        [0x4A4A52, 0xE2E2EA, 0x16161C, 0xC7C4D0, 0x46464E, 0xE2E2EA],
        [0x9C4346, 0xFFDAD8, 0x400008, 0xFFB3B1, 0x7E2C2F, 0xFFDAD8],
        [0x00696D, 0x9CF0F4, 0x002022, 0x80D4D8, 0x004F52, 0x9CF0F4],
        [0x815512, 0xFFDDB6, 0x291800, 0xF8BD6F, 0x624000, 0xFFDDB6],
        [0x5B4BC1, 0xE5DEFF, 0x170064, 0xC6BEFF, 0x4434B0, 0xE5DEFF],
      ];
      // 本用例只核对 10 套经典手写色板；Telegram 强调色板由 theme_accent_test 覆盖。
      final presets = ColorSchemeType.values
          .where((c) => c != ColorSchemeType.dynamic && !c.usesAccentPalette)
          .toList();
      expect(presets.length, primaryPairs.length);
      for (final dark in [false, true]) {
        final offset = dark ? 3 : 0;
        final neutral = dark
            ? AppTheme.darkTheme(null)
            : AppTheme.lightTheme(null);
        expect(
          neutral.colorScheme.surface,
          Color(dark ? 0xFF10171C : 0xFFF7F9FB),
        );
        expect(
          neutral.colorScheme.onSurface,
          Color(dark ? 0xFFEAF0F5 : 0xFF172A36),
        );
        for (final (index, choice) in presets.indexed) {
          final theme = dark
              ? AppTheme.darkTheme(null, choice)
              : AppTheme.lightTheme(null, choice);
          final palette = primaryPairs[index]
              .skip(offset)
              .take(3)
              .map((rgb) => Color(0xFF000000 | rgb))
              .toList();
          final reason = '$choice $dark';
          expect(
            _neutralRoles(theme.colorScheme),
            _neutralRoles(neutral.colorScheme),
            reason: reason,
          );
          int taps = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationDuration: Duration.zero,
              builder: _largeText,
              home: Scaffold(
                appBar: AppBar(title: const Text('本地库')),
                body: ListView(
                  children: [
                    WorkFileRow(
                      name: '当前播放的音轨',
                      kind: WorkFileKind.audio,
                      dense: true,
                      current: true,
                      playing: true,
                      metadata: const ['01:11'],
                      onTap: () => taps++,
                    ),
                    FilledButton(
                      onPressed: () => taps++,
                      child: const Text('播放全部'),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final row = find.byType(WorkFileRow);
          final rowMaterial = tester.widget<Material>(
            find.descendant(of: row, matching: find.byType(Material)).first,
          );
          final rowTitle = _paragraph(tester, '当前播放的音轨');
          final metadata = _paragraph(tester, '音频 · 01:11 · 正在播放');
          expect(rowMaterial.color, palette[1], reason: reason);
          expect(rowTitle.text.style?.color, palette[2], reason: reason);
          expect(metadata.text.style?.color, palette[2], reason: reason);
          expect(rowTitle.text.style?.fontSize, 14);
          expect(rowTitle.text.style?.height, 1.3);
          expect(metadata.text.style?.fontSize, 11);
          expect(metadata.text.style?.height, 1.3);
          expect(
            metadata.text.style?.fontFeatures,
            contains(const FontFeature.tabularFigures()),
          );
          expect(rowTitle.didExceedMaxLines, isFalse, reason: reason);
          final header = _paragraph(tester, '本地库');
          expect(header.text.style?.fontSize, 24);
          expect(header.text.style?.fontWeight, FontWeight.w700);
          expect(header.didExceedMaxLines, isFalse, reason: reason);
          final play = find.byType(FilledButton);
          final playMaterial = tester.widget<Material>(
            find.descendant(of: play, matching: find.byType(Material)).first,
          );
          final playText = _paragraph(tester, '播放全部');
          expect(playMaterial.color, palette[0], reason: reason);
          expect(playMaterial.shape, isA<StadiumBorder>());
          expect(
            contrast(playText.text.style!.color!, playMaterial.color!),
            greaterThanOrEqualTo(4.5),
            reason: reason,
          );
          await tester.tap(row);
          await tester.tap(play);
          expect(taps, 2, reason: reason);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  test(
    'dynamic light and dark schemes reach all components without preset overrides',
    () {
      for (final brightness in Brightness.values) {
        final dark = brightness == Brightness.dark;
        final injected = ColorScheme.fromSeed(
          seedColor: dark ? const Color(0xFF8B537E) : const Color(0xFF426F38),
          brightness: brightness,
          contrastLevel: 0.5,
        );
        final theme = dark
            ? AppTheme.darkTheme(injected, ColorSchemeType.dynamic)
            : AppTheme.lightTheme(injected, ColorSchemeType.dynamic);
        expect(theme.colorScheme, injected);
        expect(theme.scaffoldBackgroundColor, injected.surface);
        expect(theme.cardTheme.color, injected.surfaceContainerLow);
        expect(
          theme.bottomSheetTheme.backgroundColor,
          injected.surfaceContainerHigh,
        );
        expect(
          theme.navigationBarTheme.indicatorColor,
          injected.primaryContainer,
        );
        _expectReadable(injected, 'dynamic $brightness');
        expect(
          (dark
                  ? AppTheme.darkTheme(null, ColorSchemeType.dynamic)
                  : AppTheme.lightTheme(null, ColorSchemeType.dynamic))
              .colorScheme,
          (dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null))
              .colorScheme,
        );
      }
    },
  );

  test('light and dark surfaces keep readable text and primary actions', () {
    for (final dark in [false, true]) {
      for (final choice in ColorSchemeType.values) {
        final theme = dark
            ? AppTheme.darkTheme(null, choice)
            : AppTheme.lightTheme(null, choice);
        _expectReadable(theme.colorScheme, '$choice $dark');
      }
    }
  });
  testWidgets('subtitle preview uses theme time and body roles at 200%', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final theme = AppTheme.darkTheme(null);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: _largeText,
        home: const SubtitlePreviewScreen(
          source: SubtitlePreviewSource(
            title: '试听字幕.srt',
            textContent: '1\n00:00:11,000 --> 00:00:15,000\n这是用于测试的中文试听字幕。\n',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final time = _paragraph(tester, '00:11');
    expect(
      time.text.style?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    expect(time.text.style?.color, theme.colorScheme.primary);
    expect(time.size.height, lessThanOrEqualTo(2 * time.preferredLineHeight));
    final subtitle = _paragraph(tester, '这是用于测试的中文试听字幕。');
    expect(subtitle.text.style?.fontSize, 16);
    expect(subtitle.text.style?.height, 1.5);
    expect(subtitle.text.style?.color, theme.colorScheme.onSurface);
    expect(subtitle.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'empty and artwork layouts support small screens and large text $dark',
      (tester) async {
        tester.view.physicalSize = const Size(750, 1334);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: LibraryEmptyState(
                icon: Icons.library_music_outlined,
                title: '把喜欢的声音留在身边',
                message: '添加音频目录，自动整理本地作品与字幕。',
                action: FilledButton(
                  onPressed: () {},
                  child: const Text('添加音频目录'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('添加音频目录'), findsOneWidget);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: const [
                  SizedBox(width: 44, height: 44, child: ArtworkPlaceholder()),
                  SizedBox(
                    width: 280,
                    height: 180,
                    child: ArtworkPlaceholder(label: '本地作品'),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('本地作品'), findsOneWidget);
      },
    );
  }
}
