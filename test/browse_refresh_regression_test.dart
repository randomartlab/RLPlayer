import 'dart:async';
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/online_provider.dart';
import 'package:kiko_local/src/providers/review_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/screens/online_work_detail_screen.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/net_meta_service.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/widgets/file_tree_view.dart';
import 'package:kiko_local/src/models/work.dart';

const fixtureWork = OnlineWork(
  id: 123456,
  sourceId: 'RJ123456',
  title: '稳定浏览测试',
);
const fixtureTree = [
  OnlineFileNode(
    type: 'folder',
    title: '目录 A',
    children: [
      OnlineFileNode(
        type: 'folder',
        title: '子目录 B',
        children: [OnlineFileNode(type: 'audio', title: '01.mp3', hash: 'one')],
      ),
    ],
  ),
];

class BrowseApi extends KikoeruApiService {
  int details = 0, trackLoads = 0, pages = 0;
  List<OnlineFileNode> tree = fixtureTree;
  Object? trackError;
  Completer<List<OnlineFileNode>>? pendingTracks;
  @override
  Future<OnlineWork> getWork(int id) async {
    details++;
    return fixtureWork;
  }

  @override
  Future<List<OnlineFileNode>> getTracks(int id, {bool force = false}) async {
    trackLoads++;
    if (trackError != null) throw trackError!;
    return pendingTracks?.future ?? tree;
  }

  @override
  Future<OnlineWorksPage> getWorksFiltered({
    int page = 1,
    int pageSize = 20,
    String order = 'release',
    String sort = 'desc',
    int? nsfw,
    int? subtitle,
  }) async {
    pages++;
    return OnlineWorksPage(
      works: [fixtureWork],
      currentPage: page,
      totalPages: 8,
      totalItems: 160,
    );
  }
}

class BrowseMirror extends MirrorProvider {
  BrowseMirror(this.fixture) : super(initialize: false);
  final KikoeruApiService fixture;
  String selected = 'api.asmr.one';
  int tests = 0;
  @override
  KikoeruApiService get api => fixture;
  @override
  bool get initializing => false;
  @override
  String get activeHost => selected;
  @override
  Future<List<MirrorInstance>> speedTest() async {
    tests++;
    return [];
  }

  void changeHost(String host) {
    selected = host;
    fixture.switchHost(host);
    notifyListeners();
  }

  void updateLatency() => notifyListeners();
}

class BrowseAudio extends ChangeNotifier implements AudioPlayerProvider {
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
dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class BrowseSubtitles extends SubtitleLibraryProvider {
  BrowseSubtitles(LocalLibraryDatabase db)
    : super(dbProvider: () => db, collectSidecarNodes: () async => []);
  List<SubtitleEntry> fixtureEntries = [];
  void replaceEntries(List<SubtitleEntry> entries) {
    fixtureEntries = entries;
    revision++;
    notifyListeners();
  }

  @override
  Future<List<SubtitleEntry>> entriesForWork(String? code) async =>
      fixtureEntries;
}

class BrowseCoverCache implements BaseCacheManager {
  final file = MemoryFileSystem().file('/cover.png')
    ..writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    yield FileInfo(file, FileSource.Cache, DateTime(2100), url);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

DioException badResponse(int code) {
  final request = RequestOptions(path: '/api/work/1');
  return DioException(
    requestOptions: request,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: request, statusCode: code),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database raw;
  late LocalLibraryDatabase db;
  late LibraryProvider library;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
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
  });
  tearDown(() async {
    library.dispose();
    await raw.close();
  });

  test(
    'catalogue misses and auth/local errors never cause mirror failover; real outages still do',
    () async {
      final api = BrowseApi()..init('api.asmr.one');
      final mirror = BrowseMirror(api);
      for (final error in [
        StateError('作品未收录'),
        badResponse(404),
        badResponse(401),
        badResponse(429),
        FormatException('bad data'),
      ]) {
        for (var i = 0; i < 4; i++) mirror.reportRequestFailure(error: error);
      }
      expect(mirror.tests, 0);
      for (var i = 0; i < 3; i++)
        mirror.reportRequestFailure(error: badResponse(503));
      expect(mirror.tests, 1);
      for (var i = 0; i < 3; i++)
        mirror.reportRequestFailure(
          error: badResponse(503),
          host: 'api.asmr-200.com',
        );
      expect(
        mirror.tests,
        1,
        reason:
            'Late failures from another host must not punish the active host',
      );
      mirror.dispose();
      api.close();
    },
  );

  test(
    'background metadata for 12 missing works does not reload the online page',
    () async {
      var listRequests = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              if (o.path.contains('/api/work/')) {
                h.reject(
                  DioException(
                    requestOptions: o,
                    type: DioExceptionType.badResponse,
                    response: Response(requestOptions: o, statusCode: 404),
                  ),
                );
              } else if (o.path == '/api/works') {
                listRequests++;
                h.resolve(
                  Response(
                    requestOptions: o,
                    statusCode: 200,
                    data: {
                      'works': [
                        {
                          'id': 123456,
                          'source_id': 'RJ123456',
                          'title': 'page fixture',
                        },
                      ],
                      'pagination': {
                        'currentPage': o.queryParameters['page'],
                        'totalPages': 8,
                      },
                    },
                  ),
                );
              } else {
                h.resolve(
                  Response(
                    requestOptions: o,
                    statusCode: 200,
                    data: {'works': []},
                  ),
                );
              }
            },
          ),
        );
      final api = KikoeruApiService(client: dio)..init('api.asmr.one');
      final mirror = BrowseMirror(api);
      final dl = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) => h.resolve(
              Response(requestOptions: o, statusCode: 200, data: ''),
            ),
          ),
        );
      final service = NetMetaService(mirror: mirror, db: db, dlsiteClient: dl);
      final online = OnlineProvider(mirror: mirror, library: library);
      await online.goToPage(1);
      await online.goToPage(4);
      // Warm-up follows the actual missing-work fallback path twelve times.
      for (var i = 0; i < 12; i++)
        await service.getMeta('RJ${1600000 + i}', forceRefresh: true);
      expect(mirror.tests, 0);
      expect(online.currentPage, 4);
      expect(online.works.single.id, 123456);
      expect(listRequests, 2);
      online.dispose();
      mirror.dispose();
      api.close();
      dl.close();
    },
  );

  test(
    'official transport failover preserves current page; explicit different server refreshes',
    () async {
      final api = BrowseApi()..init('api.asmr.one');
      final mirror = BrowseMirror(api);
      final online = OnlineProvider(mirror: mirror, library: library);
      await online.goToPage(1);
      await online.goToPage(4);
      expect(api.pages, 2);
      mirror.changeHost('api.asmr-200.com');
      await Future<void>.delayed(Duration.zero);
      expect(online.currentPage, 4);
      expect(online.works.single.id, 123456);
      expect(api.pages, 2);
      mirror.updateLatency();
      await Future<void>.delayed(Duration.zero);
      expect(api.pages, 2);
      mirror.changeHost('http://different.test');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(api.pages, 3);
      expect(online.currentPage, 1);
      online.dispose();
      mirror.dispose();
      api.close();
    },
  );

  test(
    'resolveWork preserves network failures and retries instead of caching a null miss',
    () async {
      var down = true;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              if (down)
                h.reject(
                  DioException(
                    requestOptions: o,
                    type: DioExceptionType.connectionError,
                  ),
                );
              else
                h.resolve(
                  Response(
                    requestOptions: o,
                    statusCode: 200,
                    data: {
                      'id': 123456,
                      'source_id': 'RJ123456',
                      'title': 'recovered',
                    },
                  ),
                );
            },
          ),
        );
      final api = KikoeruApiService(client: dio)..init('api.asmr.one');
      await expectLater(
        api.resolveWork('RJ123456'),
        throwsA(isA<DioException>()),
      );
      down = false;
      expect((await api.resolveWork('RJ123456'))!.title, 'recovered');
      api.close();
    },
  );

  testWidgets(
    'online folders survive notifications, host refresh, stale results and offscreen scrolling',
    (tester) async {
      CachedNetworkImageProvider.defaultCacheManager = BrowseCoverCache();
      final api = BrowseApi()..init('api.asmr.one');
      final mirror = BrowseMirror(api);
      final online = OnlineProvider(mirror: mirror, library: library),
          reviews = ReviewProvider(mirror, library),
          audio = BrowseAudio(),
          subtitles = BrowseSubtitles(db);
      tester.view.physicalSize = const Size(400, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LibraryProvider>.value(value: library),
            ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
            ChangeNotifierProvider<OnlineProvider>.value(value: online),
            ChangeNotifierProvider<ReviewProvider>.value(value: reviews),
            ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
            ChangeNotifierProvider<SubtitleLibraryProvider>.value(
              value: subtitles,
            ),
            ChangeNotifierProvider<PrivacyModeStore>.value(
              value: PrivacyModeStore.instance,
            ),
          ],
          child: const MaterialApp(
            home: OnlineWorkDetailScreen(work: fixtureWork),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.ensureVisible(find.text('目录 A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('目录 A'));
      await tester.pump();
      await tester.ensureVisible(find.text('子目录 B'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('子目录 B'));
      await tester.pump();
      expect(find.text('01'), findsOneWidget);
      expect(api.trackLoads, 1);
      for (var i = 0; i < 4; i++) {
        mirror.updateLatency();
        library.statusChanged();
        await tester.pump();
      }
      expect(api.trackLoads, 1);
      expect(find.text('01'), findsOneWidget);
      final pending = Completer<List<OnlineFileNode>>();
      api.pendingTracks = pending;
      final originalOffset = scroll.position.pixels;
      mirror.changeHost('api.asmr-200.com');
      await tester.pump();
      await tester.pump();
      expect(
        find.text('01'),
        findsOneWidget,
        reason: 'Keep the old tree mounted while new-host request is pending',
      );
      expect(scroll.position.pixels, closeTo(originalOffset, 1));
      api.pendingTracks = null;
      mirror.changeHost('api.asmr-300.com');
      await tester.pump();
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      pending.complete([
        const OnlineFileNode(type: 'audio', title: 'stale.mp3', hash: 'stale'),
      ]);
      await tester.pump();
      await tester.pump();
      expect(find.text('stale'), findsNothing);
      expect(find.text('01'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        scroll.position.jumpTo(0);
        await tester.pump();
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
        expect(find.text('01'), findsOneWidget);
      }
      api.trackError = StateError('temporary outage');
      final refresh = tester.widget<RefreshIndicator>(
        find.byType(RefreshIndicator),
      );
      final refreshing = refresh.onRefresh();
      await tester.pump();
      await refreshing;
      await tester.pump();
      expect(find.text('01'), findsOneWidget);
      scroll.position.jumpTo(0);
      await tester.pump();
      expect(find.text('更新失败，保留当前内容 · 点击重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      online.dispose();
      reviews.dispose();
      audio.dispose();
      subtitles.dispose();
      mirror.dispose();
      api.close();
    },
  );

  for (final layout in [
    (const Size(375, 740), 1.35, false),
    (const Size(375, 740), 2.0, true),
    (const Size(740, 375), 2.0, false),
  ]) {
    testWidgets(
      'late subtitle panel never reads scroll offset as bool and restores expansion $layout',
      (tester) async {
        CachedNetworkImageProvider.defaultCacheManager = BrowseCoverCache();
        final api = BrowseApi()..init('api.asmr.one');
        api.tree = const [
          OnlineFileNode(
            type: 'folder',
            title: 'MP3',
            children: [
              OnlineFileNode(type: 'audio', title: '01.mp3', hash: 'mp3'),
            ],
          ),
          OnlineFileNode(
            type: 'folder',
            title: 'WAV',
            children: [
              OnlineFileNode(type: 'audio', title: '01.wav', hash: 'wav'),
            ],
          ),
        ];
        final mirror = BrowseMirror(api);
        final online = OnlineProvider(mirror: mirror, library: library);
        final reviews = ReviewProvider(mirror, library);
        final audio = BrowseAudio(), subtitles = BrowseSubtitles(db);
        tester.view.physicalSize = layout.$1;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<LibraryProvider>.value(value: library),
              ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
              ChangeNotifierProvider<OnlineProvider>.value(value: online),
              ChangeNotifierProvider<ReviewProvider>.value(value: reviews),
              ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
              ChangeNotifierProvider<SubtitleLibraryProvider>.value(
                value: subtitles,
              ),
              ChangeNotifierProvider<PrivacyModeStore>.value(
                value: PrivacyModeStore.instance,
              ),
            ],
            child: MaterialApp(
              theme: layout.$3 ? ThemeData.dark() : ThemeData.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(layout.$2),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: const OnlineWorkDetailScreen(work: fixtureWork),
            ),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(scroll.position.pixels, greaterThan(0));
        // Import/index results can arrive after the scroll offset was saved.
        final bucket = PageStorage.of(scroll.context);
        bucket.writeState(scroll.context, scroll.position.pixels);
        subtitles.replaceEntries([
          SubtitleEntry(
            path: '/fixture/01.lrc',
            name: '01.lrc',
            directory: 'RJ123456',
            relativePath: 'RJ123456/01.lrc',
            sizeBytes: 20,
            modifiedAt: DateTime(2026),
            source: SubtitleSource.library,
            workKey: 'RJ123456',
            matchKey: '01',
          ),
        ]);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        final panel = find.byKey(
          const PageStorageKey('online-subtitles-123456'),
        );
        await tester.scrollUntilVisible(
          panel,
          -150,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 50,
        );
        await tester.pumpAndSettle();
        expect(find.text('匹配 2 / 2 个音轨 · 自动加载'), findsOneWidget);
        await tester.tap(find.text('字幕与歌词已就绪'));
        await tester.pumpAndSettle();
        expect(find.text('01.lrc'), findsOneWidget);
        for (var i = 0; i < 5; i++) {
          scroll.position.jumpTo(0);
          await tester.pump();
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pump();
          library.statusChanged();
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
        await tester.scrollUntilVisible(
          panel,
          -150,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 50,
        );
        await tester.pumpAndSettle();
        expect(find.text('01.lrc'), findsOneWidget);
        expect(find.byType(ErrorWidget), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        online.dispose();
        reviews.dispose();
        audio.dispose();
        subtitles.dispose();
        mirror.dispose();
        api.close();
      },
    );
  }

  testWidgets(
    'local tree stays expanded when offscreen and when preceding metadata adds rows',
    (tester) async {
      final nodes = [
        const FileNode(
          id: 1,
          workId: 1,
          isDirectory: true,
          name: 'A',
          relativePath: 'A',
          parentPath: '',
        ),
        const FileNode(
          id: 2,
          workId: 1,
          isDirectory: false,
          name: '01.mp3',
          relativePath: 'A/01.mp3',
          parentPath: 'A',
          filePath: '/A/01.mp3',
        ),
        const FileNode(
          id: 3,
          workId: 1,
          isDirectory: true,
          name: 'B',
          relativePath: 'B',
          parentPath: '',
        ),
        const FileNode(
          id: 4,
          workId: 1,
          isDirectory: false,
          name: '02.mp3',
          relativePath: 'B/02.mp3',
          parentPath: 'B',
          filePath: '/B/02.mp3',
        ),
      ];
      var metadata = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (c, set) {
                update = set;
                return ListView(
                  children: [
                    const SizedBox(height: 900),
                    if (metadata) const Text('新到达的网络元数据'),
                    FileTreeView(
                      key: const ValueKey('local-tree-1'),
                      nodes: nodes,
                      onTrackTap: (_) {},
                    ),
                    const SizedBox(height: 900),
                  ],
                );
              },
            ),
          ),
        ),
      );
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scroll.position.jumpTo(850);
      await tester.pump();
      await tester.tap(find.text('展开全部'));
      await tester.pump();
      expect(find.text('02'), findsOneWidget);
      update(() => metadata = true);
      await tester.pump();
      expect(find.text('02'), findsOneWidget);
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      scroll.position.jumpTo(850);
      await tester.pump();
      expect(find.text('02'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
