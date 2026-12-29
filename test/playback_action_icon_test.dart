/// 014 统一播放/暂停反馈回归：形变图标真实时间进度、中途反向连续、
/// reduce motion 直达端点、一次点击一次回调；两个消费点用真实组件
/// （CompactPlaybackBar 直挂 / 全屏 AudioPlayerScreen + 假音频 provider）。
library;

import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/preferences_provider.dart';
import 'package:just_audio/just_audio.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/screens/audio_player_screen.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/compact_playback_bar.dart';
import 'package:kiko_local/src/widgets/playback_action_icon.dart';

Widget _iconHost({
  required bool playing,
  bool disableAnimations = false,
  Key? key,
}) {
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: MaterialApp(
      home: Scaffold(
        body: Center(
          child: PlaybackActionIcon(key: key, playing: playing, size: 48),
        ),
      ),
    ),
  );
}

double _progress(WidgetTester tester) =>
    tester.widget<AnimatedIcon>(find.byType(AnimatedIcon)).progress.value;

/// 全屏播放页假音频：真实 flip 状态 + 一次点击一次回调计数。
class _FakeAudio extends ChangeNotifier implements AudioPlayerProvider {
  bool _playing = false;
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  bool get isPlaying => _playing;
  @override
  Future<void> play() async {
    playCalls++;
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _playing = false;
    notifyListeners();
  }

  @override
  AudioTrack? get currentTrack => null;
  @override
  AudioPlayerHandler get handler => _FakeHandler();
  @override
  final lyricController = LyricController();

  @override
  void dispose() {
    lyricController.dispose();
    super.dispose();
  }

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();
  @override
  Stream<Duration?> get durationStream => const Stream<Duration?>.empty();
  @override
  Stream<Duration> get seekEvents => const Stream<Duration>.empty();
  @override
  ResolvedSubtitle get subtitleSource =>
      const ResolvedSubtitle(origin: SubtitleOrigin.none);
  @override
  bool get subtitleLoading => false;
  @override
  double get speed => 1.0;
  @override
  Duration? get duration => null;
  @override
  DateTime? get sleepAt => null;
  @override
  LoopMode get loopMode => LoopMode.off;
  @override
  Future<void> retrySubtitleMatch() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> skipToNext() async {}
  @override
  Future<void> skipToPrevious() async {}
  @override
  Future<void> cycleLoopMode() async {}
  @override
    // v1.16 新增：TTS / A–B 循环 / 续播询问默认关闭态。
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
}

class _FakeHandler extends AudioPlayerHandler {
  @override
  final AudioPlayer player = AudioPlayer();
}

Widget _audioHost(
  _FakeAudio audio, {
  bool disableAnimations = false,
  double textScale = 1,
}) {
  SharedPreferences.setMockInitialValues({});
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
      ChangeNotifierProvider<PrivacyModeStore>.value(
        value: PrivacyModeStore.instance,
      ),
      ChangeNotifierProvider<PreferencesProvider>(
        create: (_) => PreferencesProvider(),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme(null),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: const AudioPlayerScreen(),
    ),
  );
}

Finder _glyphPaint() => find.descendant(
  of: find.byType(AnimatedIcon),
  matching: find.byType(CustomPaint),
);

void _expectMainTransportCentered(WidgetTester tester, Finder button) {
  final glyph = _glyphPaint();
  final transport = find.ancestor(of: button, matching: find.byType(Row));
  final center = tester.getCenter(button);
  expect(tester.getSize(glyph), const Size.square(32));
  expect(tester.getCenter(glyph), center);
  expect(center.dx, closeTo(tester.getCenter(transport).dx, 0.01));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('首次挂载直接落在端点（无入场动画）', (tester) async {
    await tester.pumpWidget(
      _iconHost(playing: false, key: const ValueKey('a')),
    );
    await tester.pump();
    expect(_progress(tester), 0.0, reason: '播放形端点');
    await tester.pumpWidget(_iconHost(playing: true, key: const ValueKey('b')));
    await tester.pump();
    expect(_progress(tester), 1.0, reason: '暂停形端点');
  });

  testWidgets('播放→暂停：真实时间进度（中段插值、终态端点）', (tester) async {
    await tester.pumpWidget(_iconHost(playing: false));
    await tester.pump();
    await tester.pumpWidget(_iconHost(playing: true));
    await tester.pump(const Duration(milliseconds: 60)); // 160ms 中段
    final mid = _progress(tester);
    expect(mid, inExclusiveRange(0.05, 0.95), reason: '真实插值中段');
    await tester.pumpAndSettle();
    expect(_progress(tester), 1.0);
  });

  testWidgets('中途反向：相位采样连续，最终回到原端点', (tester) async {
    await tester.pumpWidget(_iconHost(playing: false));
    await tester.pump();
    await tester.pumpWidget(_iconHost(playing: true));
    await tester.pump(const Duration(milliseconds: 60));
    final towardPause = _progress(tester);
    expect(towardPause, inExclusiveRange(0.05, 0.95));

    await tester.pumpWidget(_iconHost(playing: false)); // 中途反向
    await tester.pump(const Duration(milliseconds: 60));
    expect(_progress(tester), inExclusiveRange(0.05, 0.95));
    await tester.pumpAndSettle();
    expect(_progress(tester), 0.0, reason: '连续回到播放形端点');
  });

  testWidgets('reduce motion：目标变化下一帧直达端点；恢复动画后正常插值', (tester) async {
    await tester.pumpWidget(_iconHost(playing: false, disableAnimations: true));
    await tester.pump();
    await tester.pumpWidget(_iconHost(playing: true, disableAnimations: true));
    await tester.pump();
    expect(_progress(tester), 1.0, reason: '减少动态下一帧端点');
    // 动画进行中切到减少动态：didChangeDependencies 实时复查 → 下一帧端点。
    await tester.pumpWidget(_iconHost(playing: false));
    await tester.pump();
    await tester.pumpWidget(_iconHost(playing: true));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_progress(tester), inExclusiveRange(0.05, 0.95));
    await tester.pumpWidget(
      _iconHost(
        playing: true,
        disableAnimations: true,
        key: const ValueKey('rm'),
      ),
    );
    await tester.pump();
    expect(_progress(tester), 1.0, reason: '实时复查立即落到端点');
  });

  testWidgets('CompactPlaybackBar：语义为下一动作，一次点击一次回调，图标随真实状态', (tester) async {
    tester.view.physicalSize = const Size(360, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var toggles = 0;
    var playing = false;
    late StateSetter setPlaying;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setPlaying = setState;
          return MaterialApp(
            home: Scaffold(
              bottomNavigationBar: CompactPlaybackBar(
                title: '测试音轨',
                playing: playing,
                onOpen: () {},
                onToggle: () {
                  toggles++;
                  setPlaying(() => playing = !playing);
                },
                onNext: () {},
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    // 语义 = 下一动作（未播放 → 「播放」）。
    final toggleButton = find.ancestor(
      of: find.byTooltip('播放'),
      matching: find.byType(IconButton),
    );
    expect(tester.getSize(_glyphPaint()), const Size.square(24));
    expect(tester.getCenter(_glyphPaint()), tester.getCenter(toggleButton));

    // 一次点击一次回调 + 图标真实时间进度。
    await tester.tap(toggleButton);
    await tester.pump(); // 重建 + 启动形变
    expect(toggles, 1);
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      _progress(tester),
      inExclusiveRange(0.05, 0.95),
      reason: '真实 provider 翻转后图标在插值中',
    );
    await tester.pumpAndSettle();
    expect(_progress(tester), 1.0);
    expect(find.byTooltip('暂停'), findsOneWidget);

    // 再次点击（暂停）：回调计数累计 2，图标回播放形。
    await tester.tap(
      find.ancestor(
        of: find.byTooltip('暂停'),
        matching: find.byType(IconButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(toggles, 2);
    expect(_progress(tester), 0.0);
    expect(find.byTooltip('播放'), findsOneWidget);
  });

  testWidgets('语义激活播放条与全屏按钮，各触发一次播放或暂停', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      void activate(Finder button) {
        final node = tester.getSemantics(button);
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        node.owner!.performAction(node.id, SemanticsAction.tap);
      }

      var calls = 0;
      Widget bar({required bool playing}) => MaterialApp(
        home: Scaffold(
          bottomNavigationBar: CompactPlaybackBar(
            title: '合成音轨',
            playing: playing,
            collapsed: true,
            onOpen: () => fail('语义激活不能打开播放器'),
            onToggle: () => calls++,
            onNext: () => fail('语义激活不能切歌'),
          ),
        ),
      );
      await tester.pumpWidget(bar(playing: false));
      // IconButton exposes this string as a semantic tooltip, not a label.
      activate(find.byTooltip('播放'));
      expect(calls, 1);
      await tester.pumpWidget(bar(playing: true));
      activate(find.byTooltip('暂停'));
      expect(calls, 2);

      final audio = _FakeAudio();
      addTearDown(audio.dispose);
      await tester.pumpWidget(_audioHost(audio, disableAnimations: true));
      await tester.pumpAndSettle();
      activate(find.bySemanticsLabel('播放'));
      await tester.pump();
      expect((audio.playCalls, audio.pauseCalls), (1, 0));
      activate(find.bySemanticsLabel('暂停'));
      await tester.pump();
      expect((audio.playCalls, audio.pauseCalls), (1, 1));
      expect(find.bySemanticsLabel('播放'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('紧凑尺寸：窄屏和横屏的主按钮与图标保持居中', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final audio = _FakeAudio();
    addTearDown(audio.dispose);
    for (final size in [const Size(300, 700), const Size(800, 420)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(_audioHost(audio, disableAnimations: true));
      await tester.pumpAndSettle();
      final button = find.ancestor(
        of: find.byType(PlaybackActionIcon),
        matching: find.byType(InkWell),
      );
      expect(tester.getSize(button), const Size.square(56));
      _expectMainTransportCentered(tester, button);
    }
  });

  testWidgets('200% 字号：长字幕翻译进度可读且图标不装入多位数字', (tester) async {
    final audio = _FakeAudio();
    addTearDown(audio.dispose);
    await tester.pumpWidget(_audioHost(audio, textScale: 2));
    await tester.pumpAndSettle();

    audio.lyricController.reportTranslation(running: true);
    await tester.pump();
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      isNull,
    );

    audio.lyricController.reportTranslation(done: 3125, total: 5000);
    await tester.pumpAndSettle();
    final indicator = find.byType(CircularProgressIndicator);
    expect(tester.widget<CircularProgressIndicator>(indicator).value, 0.625);
    expect(find.byTooltip('翻译中 3125/5000'), findsOneWidget);
    final button = find.ancestor(
      of: indicator,
      matching: find.byType(IconButton),
    );
    expect(tester.getCenter(indicator), tester.getCenter(button));
  });

  testWidgets('全屏播放页：假 provider 翻转真实回调（一次点击一次），快速连点重定向', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final audio = _FakeAudio();
    addTearDown(audio.dispose);
    await tester.pumpWidget(_audioHost(audio));
    await tester.pumpAndSettle();

    // 主按钮语义 = 播放（未播放）：无 tooltip，走语义节点断言。
    final buttonFinder = find.ancestor(
      of: find.byType(PlaybackActionIcon),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(buttonFinder), const Size.square(72));
    _expectMainTransportCentered(tester, buttonFinder);
    expect(tester.getSemantics(find.byType(PlaybackActionIcon)).label, '播放');

    // 点击 → 真实 play() 一次 → 状态翻转 → 语义变「暂停」。
    await tester.tap(buttonFinder);
    await tester.pump(); // 重建 + 启动形变
    await tester.pump(const Duration(milliseconds: 60));
    expect(audio.playCalls, 1);
    expect(audio.pauseCalls, 0);
    expect(audio.isPlaying, isTrue);
    expect(
      tester.getSemantics(find.byType(PlaybackActionIcon)).label,
      '暂停',
      reason: '语义始终为下一动作',
    );

    // 快速连点：重定向不丢拍，一次点击一次回调。
    await tester.tap(buttonFinder);
    await tester.tap(buttonFinder);
    await tester.pump(const Duration(milliseconds: 60));
    expect(audio.pauseCalls, 1);
    expect(audio.playCalls, 2, reason: '每次点击恰好一次回调：play→pause→play');
    expect(audio.isPlaying, isTrue, reason: '最后一次点击落在 play');
    await tester.pumpAndSettle();
    expect(_progress(tester), 1.0);
    _expectMainTransportCentered(tester, buttonFinder);
    expect(tester.getSemantics(find.byType(PlaybackActionIcon)).label, '暂停');
  });
}
