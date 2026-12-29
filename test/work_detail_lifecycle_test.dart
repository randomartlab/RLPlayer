import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/providers/online_provider.dart';
import 'package:kiko_local/src/screens/online_work_detail_screen.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/preferences_provider.dart';
import 'package:kiko_local/src/providers/review_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/screens/work_detail_screen.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/work_detail_cover.dart';

import 'browse_refresh_regression_test.dart' show BrowseApi, BrowseSubtitles;

class DetailMirror extends MirrorProvider {
  DetailMirror(this.fixture) : super(initialize: false);
  final KikoeruApiService fixture;
  @override
  KikoeruApiService get api => fixture;
}

class QuietAudio extends ChangeNotifier implements AudioPlayerProvider {
  @override
  AudioTrack? get currentTrack => null;
  @override
  bool get isPlaying => false;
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
}

class RecordingAudio extends ChangeNotifier implements AudioPlayerProvider {
  List<AudioTrack>? lastTracks;
  int? lastInitialIndex;

  @override
  AudioTrack? get currentTrack => null;
  @override
  bool get isPlaying => false;
  @override
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int initialIndex = 0,
  }) async {
    lastTracks = List.of(tracks);
    lastInitialIndex = initialIndex;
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
}

double _contentOffset(
  WidgetTester tester,
  Finder finder, {
  bool bottom = false,
}) {
  final box = tester.renderObject<RenderBox>(finder);
  return RenderAbstractViewport.of(box)
      .getOffsetToReveal(
        box,
        0,
        rect: bottom
            ? Rect.fromLTWH(0, box.size.height, box.size.width, 0)
            : null,
      )
      .offset;
}

class _OnlineDetailApi extends BrowseApi {
  static const sample = OnlineWork(
    id: 654321,
    sourceId: 'RJ654321',
    title: '在线试听：可以换行的完整作品标题',
    ratingCount: 14,
    description: '这是作品资料。试听音轨应当出现在这段资料之前。',
  );

  @override
  Future<OnlineWork> getWork(int id) async => sample;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  testWidgets('online detail shows matches and hands off its full queue once', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Database raw;
    late LocalLibraryDatabase db;
    late LibraryProvider library;
    await tester.runAsync(() async {
      raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      db = LocalLibraryDatabase.fromDatabase(raw);
      library = LibraryProvider.forDatabase(db);
      await library.ready;
      await PrivacyModeStore.instance.reloadForTest();
    });
    final api = _OnlineDetailApi()..init('http://fixture.test');
    api.tree = const [
      OnlineFileNode(type: 'audio', title: '01.mp3', hash: 'one'),
      OnlineFileNode(type: 'audio', title: '02.mp3', hash: 'two'),
      OnlineFileNode(type: 'text', title: '手记.srt', hash: 'unrelated-caption'),
    ];
    final mirror = DetailMirror(api);
    final online = OnlineProvider(mirror: mirror, library: library);
    final reviews = ReviewProvider(mirror, library);
    final audio = RecordingAudio();
    final subtitles = BrowseSubtitles(db)
      ..fixtureEntries = [
        SubtitleEntry(
          path: '/fixture/01.lrc',
          name: '01.lrc',
          directory: 'RJ654321',
          relativePath: '01.lrc',
          sizeBytes: 20,
          modifiedAt: DateTime(2026),
          source: SubtitleSource.library,
          workKey: 'RJ654321',
          matchKey: '01',
        ),
      ];
    tester.view.physicalSize = const Size(375, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      online.dispose();
      reviews.dispose();
      audio.dispose();
      subtitles.dispose();
      mirror.dispose();
      library.dispose();
      api.close();
      await raw.close();
    });
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: library),
          ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
          ChangeNotifierProvider.value(value: online),
          ChangeNotifierProvider.value(value: reviews),
          ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
          ChangeNotifierProvider<SubtitleLibraryProvider>.value(
            value: subtitles,
          ),
          ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          theme: AppTheme.lightTheme(null),
          home: const OnlineWorkDetailScreen(work: _OnlineDetailApi.sample),
        ),
      ),
    );
    expect(find.byTooltip('播放全部'), findsNothing);
    await tester.pumpAndSettle();
    final inline = find.ancestor(
      of: find.text('播放全部'),
      matching: find.byType(FilledButton),
    );
    final shortcut = find.byTooltip('播放全部');
    expect(shortcut, findsNothing);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final threshold = _contentOffset(tester, inline, bottom: true);
    expect(find.text('字幕 1/2 · 管理字幕'), findsOneWidget);
    final firstFile = find.text('01');
    final details = find.text('作品资料');
    await tester.scrollUntilVisible(
      firstFile,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    final fileOffset = _contentOffset(tester, firstFile);
    await tester.scrollUntilVisible(
      details,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(_contentOffset(tester, details), greaterThan(fileOffset));
    expect(find.text('14 评价'), findsOneWidget);
    expect(find.textContaining('0 销量'), findsNothing);

    position.jumpTo(threshold - 1);
    await tester.pumpAndSettle();
    expect(shortcut, findsNothing);
    position.jumpTo(threshold + 1);
    await tester.pumpAndSettle();
    expect(shortcut.hitTestable(), findsOneWidget);
    expect(inline.hitTestable(), findsNothing);
    await tester.tap(shortcut);
    await tester.idle();
    expect(audio.lastTracks?.map((track) => track.relativePath), [
      '01.mp3',
      '02.mp3',
    ]);
    expect(audio.lastInitialIndex, 0);
    // Do not mount an audio backend: the queue callback is the assertion.
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'complete detail retains cover, title and controls after async updates and 20 offscreen cycles at $scale',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        late Directory root;
        late Database raw;
        late LibraryProvider library;
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('rl-detail-lifecycle-');
          final workDir = Directory('${root.path}/RJ123456 中文作品专辑名')
            ..createSync();
          File('${workDir.path}/01.mp3').writeAsStringSync('test');
          File(
            '${workDir.path}/01.mp3.lrc',
          ).writeAsStringSync('[00:00.00]test');
          final cover = img.Image(width: 80, height: 60);
          img.fill(cover, color: img.ColorRgb8(20, 100, 180));
          File(
            '${workDir.path}/cover.png',
          ).writeAsBytesSync(img.encodePng(cover));
          raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
          await LocalLibraryDatabase.runMigrations(
            raw,
            from: 1,
            to: 16,
            withBaseTables: true,
          );
          final db = LocalLibraryDatabase.fromDatabase(raw);
          await db.replaceAll(
            await LocalLibraryScanner().scanRoots([root.path]),
          );
          await db.upsertNetMeta(
            NetMeta(
              rjCode: 'RJ123456',
              netTitle: 'ネットワーク参考タイトル',
              netDescription: List.filled(35, '网络参考信息段落，保持完整详情结构。').join('\n'),
              fetchedAt: DateTime.now(),
            ),
          );
          library = LibraryProvider.forDatabase(db);
          await library.ready;
          await PrivacyModeStore.instance.reloadForTest();
        });
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) => h.resolve(
                Response(
                  requestOptions: o,
                  statusCode: 200,
                  data: {
                    'id': 123456,
                    'source_id': 'RJ123456',
                    'title': 'fixture',
                  },
                ),
              ),
            ),
          );
        final api = KikoeruApiService(client: dio)..init('http://fixture.test');
        final mirror = DetailMirror(api),
            preferences = PreferencesProvider(),
            audio = QuietAudio();
        final reviews = ReviewProvider(mirror, library);
        final subtitles = SubtitleLibraryProvider(
          dbProvider: () => library.database,
          collectSidecarNodes: () async => [],
        );
        tester.view.physicalSize = const Size(375, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: library),
              ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
              ChangeNotifierProvider.value(value: preferences),
              ChangeNotifierProvider.value(value: reviews),
              ChangeNotifierProvider.value(value: subtitles),
              ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
              ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme(null),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: WorkDetailScreen(work: library.works.single),
            ),
          ),
        );
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(find.text('中文作品专辑名'), findsWidgets);
        final header = find.byType(WorkDetailCover);
        final initial = tester.getSize(header);
        final image = find.descendant(
          of: header,
          matching: find.byType(RawImage),
        );
        expect(tester.renderObject<RenderImage>(image).image, isNotNull);
        final scrolling = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        final position = scrolling.position;
        final inline = find.ancestor(
          of: find.text('播放全部', skipOffstage: false),
          matching: find.byType(FilledButton, skipOffstage: false),
        );
        final shortcut = find.byTooltip('播放全部');
        final status = find.text('喜欢', skipOffstage: false);
        expect(shortcut, findsNothing);
        expect(
          _contentOffset(tester, inline),
          lessThan(_contentOffset(tester, status)),
        );
        expect(find.text('字幕 1/1'), findsOneWidget);

        final firstFile = find.text('01');
        await tester.scrollUntilVisible(
          firstFile,
          160,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final fileOffset = _contentOffset(tester, firstFile);
        final description = find.textContaining('网络参考信息段落，保持完整详情结构。');
        await tester.scrollUntilVisible(
          description,
          160,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final prose = tester.renderObject<RenderBox>(description);
        expect(fileOffset, lessThan(_contentOffset(tester, description)));
        // With the delivered content and width unchanged, putting just this
        // retained 35-line block back before the file would add its full height.
        final oldOrderLowerBound = fileOffset + prose.size.height;
        expect(oldOrderLowerBound - fileOffset, greaterThan(400));
        debugPrint(
          '007 detail ${scale}x: first file ${fileOffset.round()}dp; '
          'same-layout metadata-first lower bound ${oldOrderLowerBound.round()}dp',
        );

        final threshold = _contentOffset(tester, inline, bottom: true);
        position.jumpTo(threshold - 1);
        await tester.pumpAndSettle();
        expect(shortcut, findsNothing);
        position.jumpTo(threshold + 1);
        await tester.pumpAndSettle();
        expect(shortcut.hitTestable(), findsOneWidget);
        expect(inline.hitTestable(), findsNothing);
        position.jumpTo(threshold - 1);
        await tester.pumpAndSettle();
        expect(shortcut, findsNothing);
        tester.view.physicalSize = const Size(470, 740);
        await tester.pumpAndSettle();
        final resizedThreshold = _contentOffset(tester, inline, bottom: true);
        expect(resizedThreshold, isNot(closeTo(threshold, 1)));
        position.jumpTo(resizedThreshold + 1);
        await tester.pumpAndSettle();
        expect(shortcut.hitTestable(), findsOneWidget);
        tester.view.physicalSize = const Size(375, 740);
        await tester.pumpAndSettle();
        position.jumpTo(0);
        await tester.pumpAndSettle();
        for (var i = 0; i < 20; i++) {
          scrolling.position.jumpTo(scrolling.position.maxScrollExtent);
          await tester.pump();
          library.statusChanged();
          await tester.pump();
          scrolling.position.jumpTo(0);
          await tester.pumpAndSettle();
          expect(shortcut, findsNothing);
          expect(tester.getSize(header), initial);
          expect(find.text('播放全部').last.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        expect(find.byType(ErrorWidget), findsNothing);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        reviews.dispose();
        subtitles.dispose();
        mirror.dispose();
        library.dispose();
        audio.dispose();
        preferences.dispose();
        api.close();
        await tester.runAsync(() async {
          await raw.close();
          await root.delete(recursive: true);
        });
      },
    );
  }

  testWidgets(
    'detail playback scopes queues to clicked directory, folder subtree and whole work',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late Database raw;
      late LibraryProvider library;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rl-detail-queue-');
        final workDir = Directory('${root.path}/RJ654321 Queue Fixture')
          ..createSync();
        File('${workDir.path}/root.mp3').writeAsStringSync('test');
        Directory('${workDir.path}/A').createSync();
        File('${workDir.path}/A/a1.mp3').writeAsStringSync('test');
        File('${workDir.path}/A/a2.mp3').writeAsStringSync('test');
        Directory('${workDir.path}/A/Sub').createSync();
        File('${workDir.path}/A/Sub/s1.mp3').writeAsStringSync('test');
        Directory('${workDir.path}/B').createSync();
        File('${workDir.path}/B/b1.mp3').writeAsStringSync('test');
        raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 16,
          withBaseTables: true,
        );
        final db = LocalLibraryDatabase.fromDatabase(raw);
        await db.replaceAll(await LocalLibraryScanner().scanRoots([root.path]));
        library = LibraryProvider.forDatabase(db);
        await library.ready;
        await PrivacyModeStore.instance.reloadForTest();
      });
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) => h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: {'id': 654321, 'source_id': 'RJ654321', 'title': 'x'},
              ),
            ),
          ),
        );
      final api = KikoeruApiService(client: dio)..init('http://fixture.test');
      final mirror = DetailMirror(api),
          preferences = PreferencesProvider(),
          audio = RecordingAudio();
      await preferences.setMetaEnabled(false);
      final reviews = ReviewProvider(mirror, library);
      final subtitles = SubtitleLibraryProvider(
        dbProvider: () => library.database,
        collectSidecarNodes: () async => [],
      );
      tester.view.physicalSize = const Size(375, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final work = library.works.single;

      Future<void> pumpDetail() async {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: library),
              ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
              ChangeNotifierProvider.value(value: preferences),
              ChangeNotifierProvider.value(value: reviews),
              ChangeNotifierProvider.value(value: subtitles),
              ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
              ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme(null),
              home: WorkDetailScreen(work: work),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      Future<void> closeDetail() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }

      // 点同目录音轨：只把同目录音轨加入队列，initialIndex 对应被点节点。
      await pumpDetail();
      await tester.ensureVisible(find.text('a2'));
      await tester.pump();
      await tester.tap(find.text('a2'));
      expect(audio.lastTracks?.map((t) => t.relativePath).toList(), [
        'A/a1.mp3',
        'A/a2.mp3',
      ]);
      expect(audio.lastInitialIndex, 1);
      await closeDetail();

      // 目录播放：递归该目录子树，DFS 顺序，从第一首开始。
      await pumpDetail();
      audio.lastTracks = null;
      audio.lastInitialIndex = null;
      await tester.ensureVisible(find.text('A'));
      await tester.pump();
      await tester.tap(find.byTooltip('播放此目录').first);
      expect(audio.lastTracks?.map((t) => t.relativePath).toList(), [
        'A/Sub/s1.mp3',
        'A/a1.mp3',
        'A/a2.mp3',
      ]);
      expect(audio.lastInitialIndex, 0);
      await closeDetail();

      // 「播放全部」按钮：整部作品全部音轨，从第一首开始。
      await pumpDetail();
      audio.lastTracks = null;
      audio.lastInitialIndex = null;
      await tester.ensureVisible(find.text('播放全部'));
      await tester.pump();
      await tester.tap(find.text('播放全部'));
      expect(audio.lastTracks?.map((t) => t.relativePath).toList(), [
        'A/Sub/s1.mp3',
        'A/a1.mp3',
        'A/a2.mp3',
        'B/b1.mp3',
        'root.mp3',
      ]);
      expect(audio.lastInitialIndex, 0);
      await closeDetail();

      // AppBar「播放全部」图标走同一入口。
      await pumpDetail();
      audio.lastTracks = null;
      audio.lastInitialIndex = null;
      final scrollable = find.byType(Scrollable).first;
      final inline = find.ancestor(
        of: find.text('播放全部'),
        matching: find.byType(FilledButton),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(find.byTooltip('播放全部'), findsNothing);
      // Use a normal viewport: the whole short fixture fits at 2000dp.
      tester.view.physicalSize = const Size(375, 400);
      await tester.pumpAndSettle();
      final playBottom = _contentOffset(tester, inline, bottom: true);
      position.jumpTo(playBottom + 1);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放全部').hitTestable());
      expect(audio.lastTracks?.map((t) => t.relativePath).toList(), [
        'A/Sub/s1.mp3',
        'A/a1.mp3',
        'A/a2.mp3',
        'B/b1.mp3',
        'root.mp3',
      ]);
      expect(audio.lastInitialIndex, 0);

      await closeDetail();
      await tester.pump(const Duration(seconds: 1));
      reviews.dispose();
      subtitles.dispose();
      mirror.dispose();
      library.dispose();
      audio.dispose();
      preferences.dispose();
      api.close();
      await tester.runAsync(() async {
        await raw.close();
        await root.delete(recursive: true);
      });
    },
  );
}
