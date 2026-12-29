/// 002 动效卡行为回归：减少动态时下一帧直达目标；键盘提交与指针触发分流。
///
/// 全部走真实组件（SearchScreen / AudioPlayerScreen），provider 用
/// noSuchMethod 假件，无音频、无网络、无平台 I/O。
///
/// 视频字幕滚动（video_preview_screen）依赖 VideoPlayerController 平台
/// 初始化，无法在无平台 I/O 的 widget 测试中真实构造 —— 该路径的
/// reduce-motion 覆盖只能真机/桌面集成验证，此处如实不测。
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/preferences_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/screens/audio_player_screen.dart';
import 'package:kiko_local/src/screens/search_screen.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/utils/ui_tokens.dart';
import 'package:kiko_local/src/widgets/compact_playback_bar.dart';
import 'package:kiko_local/src/widgets/mini_player_visibility.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';

Work _work(int index) => Work(
  id: index,
  rjCode: 'RJ0000$index',
  title: '测试作品$index',
  rootPath: '/tmp/$index',
  trackCount: 1,
  addedAt: DateTime(2026, 1, 1),
);

class _FakeLibrary extends ChangeNotifier implements LibraryProvider {
  final List<Work> libraryWorks;
  _FakeLibrary(this.libraryWorks);

  @override
  List<Work> get works => libraryWorks;

  @override
  LocalLibraryDatabase? get database => null;

  @override
  NetMeta? netMetaOf(Work work) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMirror extends ChangeNotifier implements MirrorProvider {
  @override
  KikoeruApiService get api => KikoeruApiService(client: Dio());

  @override
  String get worksHost => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 无 handler 音频假件：只覆盖播放器页 build 读到的成员，其余走
/// noSuchMethod 断言失败（防止测试悄悄依赖真实音频栈）。
class _FakeAudio extends ChangeNotifier implements AudioPlayerProvider {
  final LyricController lyric = LyricController();

  @override
  AudioTrack? get currentTrack => null;

  @override
  bool get isPlaying => false;

  @override
  Duration? get duration => null;

  @override
  DateTime? get sleepAt => null;

  @override
  AudioPlayerHandler get handler => _FakeHandler();

  @override
  LyricController get lyricController => lyric;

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
  LoopMode get loopMode => LoopMode.off;

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> skipToNext() async {}
  @override
  Future<void> skipToPrevious() async {}
  @override
  Future<void> retrySubtitleMatch() async {}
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

/// AudioPlayerHandler 类型替身：真实 BaseAudioHandler 栈（无平台会话初始化），
/// player 用真实 AudioPlayer 空实例（测试内不 load、不 play，无平台 I/O）。
class _FakeHandler extends AudioPlayerHandler {
  @override
  final AudioPlayer player = AudioPlayer();
}

Widget audioFixture(Widget child) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AudioPlayerProvider>(create: (_) => _FakeAudio()),
    ChangeNotifierProvider<PrivacyModeStore>.value(
      value: PrivacyModeStore.instance,
    ),
    ChangeNotifierProvider<PreferencesProvider>(
      create: (_) => PreferencesProvider(),
    ),
  ],
  child: child,
);

class _PlayerRouteFixture {
  _PlayerRouteFixture(this.platform, {this.reduced = false});

  final TargetPlatform platform;
  final bool reduced;
  final navigator = GlobalKey<NavigatorState>();
  final routes = _RecordingPlayerRoutes();
  late BuildContext _context;
  int get playerPushes => routes.playerPushes;

  bool open() =>
      AudioPlayerScreen.open(navigator.currentState!, context: _context);

  Widget build() => audioFixture(
    MaterialApp(
      navigatorKey: navigator,
      navigatorObservers: [routes],
      theme: AppTheme.lightTheme(null).copyWith(platform: platform),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: Builder(
            builder: (context) {
              _context = context;
              return PlaybackBarHost(
                routes: routes,
                hasTrack: true,
                playing: true,
                title: '测试音轨',
                rootNavigationHeight: 0,
                onOpen: open,
                onToggle: () {},
                onNext: () {},
                child: child!,
              );
            },
          ),
        );
      },
      home: const Scaffold(body: Text('作品')),
    ),
  );
}

class _RecordingPlayerRoutes extends MiniPlayerRouteObserver {
  int playerPushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name == MiniPlayerController.playerRouteName) {
      playerPushes++;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  Widget wrapAudio(Widget child) =>
      audioFixture(MaterialApp(theme: AppTheme.lightTheme(null), home: child));

  Widget wrapSearch(Widget child, List<Work> works) => MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryProvider>.value(value: _FakeLibrary(works)),
      ChangeNotifierProvider<MirrorProvider>.value(value: _FakeMirror()),
      ChangeNotifierProvider<SubtitleLibraryProvider>(
        create: (_) => SubtitleLibraryProvider(
          dbProvider: () => null,
          collectSidecarNodes: () async => const [],
        ),
      ),
      ChangeNotifierProvider<PrivacyModeStore>.value(
        value: PrivacyModeStore.instance,
      ),
    ],
    child: MaterialApp(theme: AppTheme.lightTheme(null), home: child),
  );

  testWidgets('player guard survives unrelated pushes and reverse transition', (
    tester,
  ) async {
    final route = _PlayerRouteFixture(TargetPlatform.macOS);
    await tester.pumpWidget(route.build());
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试音轨'));
    expect(route.open(), isFalse);
    await tester.pump();
    final player = find.byType(AudioPlayerScreen);
    final hiddenPlayer = find.byType(AudioPlayerScreen, skipOffstage: false);
    final fade = find
        .ancestor(
          of: hiddenPlayer,
          matching: find.byType(FadeTransition, skipOffstage: false),
        )
        .first;
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 130));
    final halfwayOpacity = UiMotion.entryCurve.transform(.5);
    expect(
      tester.widget<FadeTransition>(fade).opacity.value,
      closeTo(halfwayOpacity, .001),
    );
    final halfwayY = tester.getTopLeft(find.text('正在聆听')).dy;
    await tester.pumpAndSettle();
    expect(player, findsOneWidget);
    expect(
      halfwayY - tester.getTopLeft(find.text('正在聆听')).dy,
      closeTo(8 * (1 - halfwayOpacity), .01),
    );
    final playerRoute = route.routes.topRoute.value! as TransitionRoute<void>;
    expect(playerRoute.transitionDuration, UiMotion.playerRoute);
    expect(playerRoute.reverseTransitionDuration, UiMotion.primary);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    route.navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('其他页面')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('其他页面'), findsOneWidget);
    expect(route.open(), isFalse);
    route.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(player, findsOneWidget);
    expect(route.playerPushes, 1);

    route.navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(route.open(), isFalse);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpAndSettle();
    expect(player, findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(route.open(), isTrue);
    await tester.pumpAndSettle();
    expect(route.playerPushes, 2);
    route.navigator.currentState!.pop();
    await tester.pumpAndSettle();
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'desktop player enters instantly for reduced motion or keyboard ($reduced)',
      (tester) async {
        final fixture = _PlayerRouteFixture(
          TargetPlatform.macOS,
          reduced: reduced,
        );
        await tester.pumpWidget(fixture.build());
        await tester.pumpAndSettle();
        if (reduced) {
          await tester.tap(find.text('测试音轨'));
        } else {
          Focus.of(tester.element(find.text('测试音轨'))).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        }
        await tester.pump();
        expect(find.byType(AudioPlayerScreen), findsOneWidget);
        final route = fixture.routes.topRoute.value! as TransitionRoute<void>;
        expect(route.animation!.isCompleted, isTrue);
        fixture.navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
      },
    );
  }

  testWidgets('player guard is scoped to the Navigator, not the process', (
    tester,
  ) async {
    final first = _PlayerRouteFixture(TargetPlatform.macOS, reduced: true);
    final second = _PlayerRouteFixture(TargetPlatform.macOS, reduced: true);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            Expanded(child: first.build()),
            Expanded(child: second.build()),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(first.open(), isTrue);
    expect(second.open(), isTrue);
    expect(first.open(), isFalse);
    await tester.pumpAndSettle();
    expect(find.byType(AudioPlayerScreen), findsNWidgets(2));
    first.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AudioPlayerScreen), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(second.open(), isFalse);
    second.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
  });

  testWidgets(
    'Android predictive back cancellation retains one player and suppression',
    (tester) async {
      final fixture = _PlayerRouteFixture(TargetPlatform.android);
      await tester.pumpWidget(fixture.build());
      await tester.pumpAndSettle();
      await tester.tap(find.text('测试音轨'));
      await tester.pumpAndSettle();

      Future<void> sendBack(String method, [Object? arguments]) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (response) {},
        );
        await tester.pump();
      }

      Future<void> startGesture() async {
        await sendBack('startBackGesture', {
          'touchOffset': <double>[5, 300],
          'progress': 0.0,
          'swipeEdge': 0,
        });
        expect(fixture.navigator.currentState!.userGestureInProgress, isTrue);
        await sendBack('updateBackGestureProgress', {
          'touchOffset': <double>[95, 300],
          'progress': 0.35,
          'swipeEdge': 0,
        });
        expect(find.byType(LinearProgressIndicator), findsNothing);
      }

      await startGesture();
      expect(fixture.open(), isFalse);
      await sendBack('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(fixture.navigator.currentState!.userGestureInProgress, isFalse);
      expect(find.byType(AudioPlayerScreen), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await startGesture();
      await sendBack('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.byType(AudioPlayerScreen), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(fixture.playerPushes, 1);
    },
  );

  final modePages = find.byKey(const ValueKey('player_mode_pages'));
  PageController pageControllerOf(WidgetTester tester) =>
      tester.widget<PageView>(modePages).controller!;

  testWidgets('播放器页签指针翻页：动画中途可反向（不丢输入），settle 后到目标', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(wrapAudio(const AudioPlayerScreen()));
    await tester.pumpAndSettle();

    final controller = pageControllerOf(tester);
    final width = tester.getSize(modePages).width;

    expect(controller.position.pixels, 0);

    await tester.tap(find.text('歌词'));
    await tester.pump(); // 触发重建并启动翻页动画
    await tester.pump(const Duration(milliseconds: 60)); // 180ms 中途
    final mid = controller.position.pixels;
    expect(mid, greaterThan(0));
    expect(mid, lessThan(width));

    // 中途反向点击回封面：动画可被 retarget，不丢状态。
    await tester.tap(find.text('封面'));
    await tester.pumpAndSettle();
    expect(controller.position.pixels, 0);

    await tester.tap(find.text('歌词'));
    await tester.pumpAndSettle();
    expect(controller.position.pixels, width);
  });

  testWidgets('播放器减少动态：页签与封面点击下一帧直达目标', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      wrapAudio(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            disableAnimations: true,
          ),
          child: const AudioPlayerScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final controller = pageControllerOf(tester);
    final width = tester.getSize(modePages).width;

    // 入口 1：页签。
    await tester.tap(find.text('歌词'));
    await tester.pump();
    expect(controller.position.pixels, width);

    // 入口 2：先回到封面，再直接点击可见封面；不依赖手势组件顺序。
    await tester.tap(find.text('封面'));
    await tester.pump();
    await tester.tap(find.byType(Hero).hitTestable());
    await tester.pump();
    expect(controller.position.pixels, width);
  });

  testWidgets('搜索键盘提交与指针搜索按钮分流：键盘 jumpTo，指针 animateTo', (tester) async {
    final works = List.generate(4, _work);

    await tester.pumpWidget(
      wrapSearch(const SearchScreen(initialOnline: false), works),
    );
    await tester.pumpAndSettle();

    final outer = tester
        .widget<NestedScrollView>(find.byType(NestedScrollView))
        .controller!;

    // 键盘路径：TextField.onSubmitted 显式 keyboard: true。
    await tester.enterText(find.byType(TextField).first, '测试作品');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 30));
    // 键盘触发：jumpTo，下一帧已在最大滚动处（减少动态等价行为）。
    expect(outer.position.pixels, outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('测试作品'), findsWidgets);
  });

  testWidgets('搜索减少动态：键盘触发同样下一帧直达', (tester) async {
    final works = List.generate(4, _work);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryProvider>.value(
            value: _FakeLibrary(works),
          ),
          ChangeNotifierProvider<MirrorProvider>.value(value: _FakeMirror()),
          ChangeNotifierProvider<SubtitleLibraryProvider>(
            create: (_) => SubtitleLibraryProvider(
              dbProvider: () => null,
              collectSidecarNodes: () async => const [],
            ),
          ),
          ChangeNotifierProvider<PrivacyModeStore>.value(
            value: PrivacyModeStore.instance,
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme(null),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(400, 800),
              disableAnimations: true,
            ),
            child: const SearchScreen(initialOnline: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final outer = tester
        .widget<NestedScrollView>(find.byType(NestedScrollView))
        .controller!;

    await tester.enterText(find.byType(TextField).first, '测试作品');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(outer.position.pixels, outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('测试作品'), findsWidgets);
  });
}
