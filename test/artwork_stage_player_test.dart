import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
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
import 'package:kiko_local/src/widgets/player/artwork_stage.dart';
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
  Future<void> seek(Duration position) async {}
  @override
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int initialIndex = 0,
  }) async {}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late Directory _dir;
  late _Audio audio;

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('rl-artwork-player-');
    audio = _Audio();
    final file = File('${_dir.path}/cover.png');
    file.writeAsBytesSync(img.encodePng(img.Image(width: 12, height: 9)));
    audio.present(
      AudioTrack(
        id: 'a',
        title: '合成曲目',
        source: 'asset:a',
        artworkPath: file.path,
      ),
    );
    audio.lyricController.lyrics = Lyrics.parse(
      '[00:01.00]第一句\n[00:02.00]第二句',
    );
    audio.lyricController.locateTo(const Duration(seconds: 1, milliseconds: 500));
  });

  tearDown(() async {
    await PrivacyModeStore.instance.setEnabled(false);
    audio.dispose();
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  });

  testWidgets('画面页左滑不切歌词页；点画面与页签可切歌词；歌词页右滑回画面', (tester) async {
    tester.view.physicalSize = const Size(400, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
          ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
          ChangeNotifierProvider(create: (_) => PreferencesProvider()),
          ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
          ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme(null),
          home: const AudioPlayerScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final modePages = find.byKey(const ValueKey('player_mode_pages'));
    final controller = tester.widget<PageView>(modePages).controller!;
    expect(controller.page, closeTo(0, .001));

    // 画面模式：在画面上左滑，外层不得翻到歌词页。
    await tester.fling(
      find.byKey(const ValueKey('artwork_stage_pager')),
      const Offset(-280, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(0, .001), reason: '画面页的水平滑动只归内层翻图');

    // 叠加歌词显示当前句，且原封面下的迷你行不再重复出现。
    expect(find.text('第一句'), findsOneWidget);

    // 点画面：进入传统歌词页（原入口保留）。
    await tester.tap(find.byType(ArtworkStage));
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(1, .001));
    expect(find.byType(LyricView).hitTestable(), findsOneWidget);

    // 歌词页右滑：回到画面。
    await tester.drag(find.byType(LyricView), const Offset(280, 0));
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(0, .001));

    // 页签进入歌词页，页签回画面。
    await tester.tap(find.text('歌词'));
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(1, .001));
    await tester.tap(find.text('封面'));
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(0, .001));
  });
}
