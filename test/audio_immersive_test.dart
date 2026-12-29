import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:just_audio/just_audio.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/player_lyric_settings.dart';
import 'package:kiko_local/src/providers/preferences_provider.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/screens/audio_player_screen.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/utils/ui_tokens.dart';
import 'package:kiko_local/src/widgets/artwork_image.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Handler implements AudioPlayerHandler {
  @override
  final player = _PositionOnlyPlayer();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PositionOnlyPlayer implements AudioPlayer {
  @override
  Duration get position => Duration.zero;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio extends ChangeNotifier implements AudioPlayerProvider {
  final _handler = _Handler();
  final _lyrics = LyricController();
  final _positions = StreamController<Duration>.broadcast(sync: true);
  AudioTrack? _track;
  int queueChanges = 0;
  int seeks = 0;
  @override
  AudioTrack? get currentTrack => _track;
  @override
  bool get isPlaying => true;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  DateTime? get sleepAt => null;
  @override
  AudioPlayerHandler get handler => _handler;
  @override
  LyricController get lyricController => _lyrics;
  @override
  Stream<Duration> get positionStream => _positions.stream;

  void advance(int second) => _positions.add(Duration(seconds: second));
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<Duration> get seekEvents => const Stream.empty();
  @override
  ResolvedSubtitle get subtitleSource =>
      const ResolvedSubtitle(origin: SubtitleOrigin.none);
  @override
  bool get subtitleLoading => false;
  @override
  double get speed => 1;
  @override
  LoopMode get loopMode => LoopMode.off;
  @override
  Future<void> seek(Duration position) async {
    seeks++;
  }

  @override
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int initialIndex = 0,
  }) async {
    queueChanges++;
  }

  @override
    @override
  String? get ttsNotice => null;
  @override
  bool get resumePromptPending => false;
  @override
  Duration get resumePromptPosition => Duration.zero;
  @override
  bool get abLoopActive => false;
  @override
  Duration? get abLoopPendingStart => null;
  @override
  bool get ttsEnabled => false;
  @override
  bool get ttsSpeaking => false;
  @override
  Future<void> restartFromBeginning() async {}
  @override
  void acceptResumePrompt() {}
  @override
  void clearABLoop() {}
  @override
  void markABStart() {}
  @override
  void markABEnd() {}
  @override
  Future<void> toggleTts() async {}
dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void present(AudioTrack track) {
    _track = track;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_positions.close());
    _lyrics.dispose();
    super.dispose();
  }
}

const _enter = '进入沉浸模式';
const _exit = '退出沉浸模式';
final _artwork = find.byType(ArtworkImage, skipOffstage: false);
final _hero = find.byType(Hero, skipOffstage: false);

class _Fixture {
  final navigator = GlobalKey<NavigatorState>();
  final audio = _Audio();
  final privacy = PrivacyModeStore.instance;

  Future<void> open(
    WidgetTester tester, {
    bool reduced = false,
    Size size = const Size(400, 850),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(audio.dispose);
    audio.lyricController.lyrics = Lyrics(
      lines: [
        for (var i = 0; i < 60; i++)
          LyricLine(
            timestamp: Duration(seconds: i),
            text: '合成字幕 $i',
          ),
      ],
    );
    audio.lyricController.locateTo(const Duration(seconds: 30));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
          ChangeNotifierProvider.value(value: privacy),
          ChangeNotifierProvider(create: (_) => PreferencesProvider()),
          ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
          ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          theme: AppTheme.lightTheme(null),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: Text('测试作品')),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AudioPlayerScreen()),
    );
    await _settle(tester);
  }
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle(
    const Duration(milliseconds: 50),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 2),
  );
}

PageController _page(WidgetTester tester) => tester
    .widget<PageView>(
      find.byKey(const ValueKey('player_mode_pages'), skipOffstage: false),
    )
    .controller!;

Future<void> _expectDecodedCover(
  WidgetTester tester,
  Finder raw,
  int width,
) async {
  for (var i = 0; i < 20; i++) {
    if (raw.evaluate().isNotEmpty &&
        tester.renderObject<RenderImage>(raw).image?.width == width) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
  expect(tester.renderObject<RenderImage>(raw).image?.width, width);
}

Animation<double> _controlOpacity(WidgetTester tester) {
  final fades = find.ancestor(
    of: find.byType(AppBar),
    matching: find.byType(FadeTransition),
  );
  return tester.widgetList<FadeTransition>(fades).first.opacity;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PrivacyModeStore.instance.reloadForTest();
  });

  testWidgets('360dp at 200% and a short landscape preserve transport taps', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.open(
      tester,
      reduced: true,
      size: const Size(360, 700),
      textScale: 2,
    );
    expect(find.byTooltip(_enter).hitTestable(), findsOneWidget);
    for (final size in [const Size(700, 360), const Size(400, 350)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final exception = tester.takeException();
      expect(exception, isNull, reason: 'At $size and 200%');
      for (final control in ['上一首', '下一首', '后退10秒', '前进10秒']) {
        expect(find.byTooltip(control).hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byTooltip('前进10秒'));
      await tester.pump();
    }
    expect(fixture.audio.seeks, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'cover center, edge and background exit once without changing pages',
    (tester) async {
      final fixture = _Fixture();
      await fixture.open(tester, reduced: true);
      final cover = tester.element(_artwork);
      final scaffold = tester.element(
        find.descendant(
          of: find.byType(AudioPlayerScreen),
          matching: find.byType(Scaffold),
        ),
      );
      final page = _page(tester);
      final semantics = tester.ensureSemantics();
      try {
        for (final tap in [
          (Rect bounds) => bounds.center,
          (Rect bounds) => bounds.topRight + const Offset(-2, 2),
          (Rect bounds) => const Offset(8, 90),
        ]) {
          await tester.longPress(_hero.hitTestable());
          await tester.pump();
          expect(find.bySemanticsLabel(_exit), findsOneWidget);
          expect(find.byTooltip('播放队列').hitTestable(), findsNothing);
          expect(tester.element(_artwork), same(cover));
          final immersiveBounds = tester.getRect(_hero);
          expect(
            immersiveBounds.width / immersiveBounds.height,
            closeTo(4 / 3, .001),
          );
          await tester.tapAt(tap(immersiveBounds));
          await tester.pump();
          expect(find.bySemanticsLabel(_exit), findsNothing);
          expect(_page(tester), same(page));
          expect(page.page, closeTo(0, .001));
          expect(tester.element(_artwork), same(cover));
          expect(
            tester.element(
              find.descendant(
                of: find.byType(AudioPlayerScreen),
                matching: find.byType(Scaffold),
              ),
            ),
            same(scaffold),
          );
        }
        expect(fixture.audio.queueChanges, 0);
        expect(fixture.audio.seeks, 0);
      } finally {
        semantics.dispose();
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'immersive fade reverses continuously and focus cannot activate hidden controls',
    (tester) async {
      final fixture = _Fixture();
      await fixture.open(tester);
      final semantics = tester.ensureSemantics();
      try {
        final enter = find.byTooltip(_enter);
        final enterIcon = find.descendant(
          of: enter,
          matching: find.byIcon(Icons.fullscreen),
        );
        final focus = Focus.of(tester.element(enterIcon));
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(find.bySemanticsLabel(_exit), findsOneWidget);
        expect(find.bySemanticsLabel('播放队列'), findsNothing);
        expect(focus.canRequestFocus, isFalse);
        expect(focus.hasFocus, isFalse);
        final opacity = _controlOpacity(tester);
        expect(opacity.value, 1);
        await tester.pump(const Duration(milliseconds: 70));
        final midway = opacity.value;
        expect(midway, closeTo(1 - UiMotion.entryCurve.transform(.5), .001));
        await tester.tapAt(tester.getCenter(_hero));
        await tester.pump();
        expect(opacity.value, closeTo(midway, .001));
        await tester.pump(const Duration(milliseconds: 90));
        expect(
          opacity.value,
          closeTo(
            midway + (1 - midway) * UiMotion.entryCurve.transform(.5),
            .001,
          ),
        );
        final returning = opacity.value;
        await tester.tap(enter);
        await tester.pump();
        expect(opacity.value, closeTo(returning, .001));
        await tester.pump(UiMotion.exit);
        expect(opacity.value, 0);
        expect(_hero, findsOneWidget);
        expect(find.bySemanticsLabel(_exit), findsOneWidget);
      } finally {
        semantics.dispose();
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('changing tracks resumes manual lyric follow without a seek', (
    tester,
  ) async {
    final fixture = _Fixture();
    final audio = fixture.audio;
    final lyrics = audio.lyricController;
    audio.present(const AudioTrack(id: 'a', title: 'A', source: 'asset:a'));
    await fixture.open(tester, reduced: true);
    await tester.tap(find.text('歌词'));
    await _settle(tester);
    final view = find.byType(LyricView);
    final scroll = find.descendant(of: view, matching: find.byType(Scrollable));
    double offset() => tester.state<ScrollableState>(scroll).position.pixels;
    final followed = offset();
    await tester.drag(view, const Offset(0, 170));
    await _settle(tester);
    final manual = offset();
    expect(manual, lessThan(followed - 80));

    lyrics.setTranslation({'合成字幕 31': '已翻译'});
    lyrics.toggleTranslation();
    lyrics.setOffset(const Duration(milliseconds: 100));
    final settings = tester.element(view).read<PlayerLyricSettingsProvider>();
    await settings.setFullActiveFontSize(22);
    audio.advance(55);
    await _settle(tester);
    expect(offset(), closeTo(manual, 1));

    // Production reuses the controller and clears the old subtitle while the
    // new one loads; playback resumes without sending an explicit seek.
    lyrics.lyrics = null;
    audio.present(const AudioTrack(id: 'b', title: 'B', source: 'asset:b'));
    await _settle(tester);
    lyrics.lyrics = Lyrics(
      lines: [
        for (var i = 0; i < 60; i++)
          LyricLine(
            timestamp: Duration(seconds: i),
            text: '第二首 $i',
          ),
      ],
    );
    audio.advance(54);
    await _settle(tester);
    expect(audio.lyricController, same(lyrics));
    expect(audio.seeks, 0);
    expect(
      tester.getCenter(find.text('第二首 54')).dy,
      closeTo(tester.getCenter(view).dy, 1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'lyrics and current artwork survive immersive rotation and back',
    (tester) async {
      final fixture = _Fixture();
      final directory = Directory.systemTemp.createTempSync('rl-immersive-');
      addTearDown(() => directory.deleteSync(recursive: true));
      AudioTrack track(String key, int width) {
        final file = File('${directory.path}/$key.png');
        file.writeAsBytesSync(
          img.encodePng(
            img.fill(
              img.Image(width: width, height: 12),
              color: img.ColorRgb8(60, 140, 220),
            ),
          ),
        );
        return AudioTrack(
          id: key,
          title: '合成曲目 $key',
          source: 'asset:$key',
          artworkPath: file.path,
        );
      }

      fixture.audio.present(track('a', 13));
      await tester.runAsync(() => fixture.privacy.setEnabled(true));
      await fixture.open(tester, reduced: true);
      await tester.tap(find.text('歌词'));
      await _settle(tester);
      final lyric = find.byType(LyricView, skipOffstage: false);
      final lyricState = tester.state(lyric);
      final scrollFinder = find.descendant(
        of: lyric,
        matching: find.byType(Scrollable, skipOffstage: false),
      );
      final scroll = tester.state<ScrollableState>(scrollFinder).position;
      final target = scroll.pixels;
      final page = _page(tester);
      final cover = tester.element(_artwork);
      final raw = find.descendant(
        of: _artwork,
        matching: find.byType(RawImage, skipOffstage: false),
      );
      await _expectDecodedCover(tester, raw, 13);
      final firstFrame = tester.renderObject<RenderImage>(raw).image;
      expect(page.page, closeTo(1, .001));
      await tester.tap(find.byTooltip(_enter));
      await _settle(tester);
      expect(_controlOpacity(tester).value, 0);
      expect(tester.state(lyric), same(lyricState));
      expect(scroll.pixels, target);
      expect(tester.element(_artwork), same(cover));
      expect(tester.renderObject<RenderImage>(raw).image, same(firstFrame));

      tester.view.physicalSize = const Size(850, 400);
      await _settle(tester);
      expect(_hero, findsOneWidget);
      expect(tester.state(lyric), same(lyricState));
      fixture.audio.present(track('b', 17));
      await tester.pump();
      if (raw.evaluate().isNotEmpty) {
        expect(tester.renderObject<RenderImage>(raw).image?.width, isNot(13));
      }
      await _expectDecodedCover(tester, raw, 17);
      expect(
        find.ancestor(of: raw, matching: find.byType(ImageFiltered)),
        findsOneWidget,
      );
      tester.view.physicalSize = const Size(400, 850);
      await _settle(tester);
      expect(tester.state(lyric), same(lyricState));
      expect(_page(tester), same(page));
      expect(page.page, closeTo(1, .001));

      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(AudioPlayerScreen), findsOneWidget);
      expect(find.byTooltip(_enter).hitTestable(), findsOneWidget);
      expect(page.page, closeTo(1, .001));
      expect(fixture.audio.lyricController.activeIndex, 30);
      expect(fixture.audio.queueChanges, 0);
      expect(fixture.audio.seeks, 0);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(AudioPlayerScreen), findsNothing);
      expect(find.text('测试作品'), findsOneWidget);
    },
  );
}
