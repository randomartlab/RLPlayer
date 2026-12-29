import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/widgets/enhanced_work_card.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/net_meta_service.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/services/work_editions.dart';
import 'package:kiko_local/src/widgets/privacy_cover_blur.dart';
import 'package:kiko_local/src/widgets/work_browse_bits.dart';
import 'package:kiko_local/src/screens/search_screen.dart';
import 'package:kiko_local/src/utils/theme.dart';

class SyncMirror extends MirrorProvider {
  SyncMirror(this.fake) : super(initialize: false);
  final KikoeruApiService fake;
  @override
  KikoeruApiService get api => fake;
}

/// 008 网格测试用：无数据库假库（仅 works 列表 + null 元数据）。
class _FakeLibrary extends ChangeNotifier implements LibraryProvider {
  _FakeLibrary(this._works);
  final List<Work> _works;
  @override
  List<Work> get works => _works;
  @override
  LocalLibraryDatabase? get database => null;
  @override
  NetMeta? netMetaOf(Work work) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('privacy never falls back to a clear local or network artwork', () {
    for (final track in [
      const AudioTrack(
        id: 'local',
        title: 'private title',
        artist: 'private circle',
        source: '/a.wav',
        artworkPath: '/cover.png',
      ),
      const AudioTrack(
        id: 'online',
        title: 'private title',
        artist: 'private circle',
        source: 'https://media.test/a.wav',
        artworkUrl: 'https://media.test/cover.png',
      ),
    ]) {
      final protected = protectedMediaItem(
        track,
        const PrivacyModeSettings(enabled: true),
      );
      expect(protected.title, '音频');
      expect(protected.artist, isNull);
      expect(protected.artUri, isNull);
      expect(
        protectedMediaItem(
          track,
          const PrivacyModeSettings(enabled: true),
          processedArtwork: Uri.file('/blur.png'),
        ).artUri,
        Uri.file('/blur.png'),
      );
      expect(
        protectedMediaItem(track, const PrivacyModeSettings()).title,
        'private title',
      );
      expect(
        protectedMediaItem(track, const PrivacyModeSettings()).artUri,
        isNotNull,
      );
    }
  });

  test(
    'edition actions exclude unavailable and wrong-source IDs; only verified result survives',
    () async {
      final requests = <String>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            requests.add(o.uri.path);
            final path = o.uri.path;
            Object data;
            if (path == '/api/work/2')
              data = {'id': 2, 'source_id': 'RJ000002', 'title': 'available'};
            else if (path.startsWith('/api/work/'))
              data = {
                'id': 99,
                'source_id': 'RJ999999',
                'title': 'wrong identity',
              };
            else
              data = {'works': <Object>[]};
            h.resolve(Response(requestOptions: o, statusCode: 200, data: data));
          },
        ),
      );
      final api = KikoeruApiService(client: dio)..init('http://fixture.test');
      final original = OnlineWork.fromJson({
        'id': 1,
        'source_id': 'RJ000001',
        'title': 'original',
        'language_editions': [
          {'workno': 'RJ000002', 'lang': 'CHI_HANS'},
          {'workno': 'RJ000003', 'lang': 'CHI_HANT'},
          {'workno': 'RJ000004', 'lang': 'KO_KR'},
        ],
      });
      final available = await availableWorkEditions(original, api);
      expect(available.map((e) => e.edition.label), ['简体中文版']);
      expect(available.single.work.id, 2);
      expect(requests, contains('/api/search/RJ3'));
      api.close();
    },
  );

  test(
    'metadata refresh is bounded; missing records retry sooner and DLsite codes retain width',
    () {
      final now = DateTime(2026, 11, 23, 12);
      expect(
        NetMeta(
          rjCode: 'RJ1',
          fetchedAt: now,
        ).needsRefresh(now: now.add(const Duration(hours: 5))),
        isFalse,
      );
      expect(
        NetMeta(
          rjCode: 'RJ1',
          fetchedAt: now,
        ).needsRefresh(now: now.add(const Duration(hours: 6))),
        isTrue,
      );
      expect(
        NetMeta(
          rjCode: 'RJ1',
          noResult: true,
          fetchedAt: now,
        ).needsRefresh(now: now.add(const Duration(minutes: 31))),
        isTrue,
      );
      expect(dlsiteCode('RJ1699648'), 'RJ01699648');
      expect(dlsiteCode('RJ123456'), 'RJ123456');
    },
  );

  test(
    'v16 persists online subtitle facts, refresh updates memory, and never changes local title',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (raw.isOpen) await raw.close();
      });
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 15,
        withBaseTables: true,
      );
      await raw.insert('works', {
        'id': 7,
        'rj_code': 'RJ01699648',
        'title': 'My original local title',
        'root_path': '/library',
        'track_count': 1,
        'added_at': 1,
      });
      await LocalLibraryDatabase.runMigrations(raw, from: 15, to: 16);
      final db = LocalLibraryDatabase.fromDatabase(raw);
      final library = LibraryProvider.forDatabase(db);
      await library.ready;
      await db.upsertNetMeta(
        NetMeta(
          rjCode: 'RJ1699648',
          netTitle: 'Online title',
          netCircle: 'Circle',
          siteHasSubtitle: true,
          captionLanguage: 'CHI_HANT',
          netDlCount: 800,
          fetchedAt: DateTime.now(),
        ),
      );
      await library.reloadWorks();
      final w = library.works.single;
      expect(w.title, 'My original local title');
      expect(library.netMetaOf(w)!.netTitle, 'Online title');
      expect(library.netMetaOf(w)!.siteHasSubtitle, isTrue);
      expect((await db.queryNetMeta('RJ1699648'))!.captionLanguage, 'CHI_HANT');
      expect(await db.queryWorkIdByRj('RJ1699648'), 7);
      expect(
        (await raw.rawQuery('pragma integrity_check')).single.values.single,
        'ok',
      );
      library.dispose();
      await raw.close();
    },
  );

  test(
    'metadata service updates an expired local record and immediately publishes online subtitle facts',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (raw.isOpen) await raw.close();
      });
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      final db = LocalLibraryDatabase.fromDatabase(raw);
      await raw.insert('works', {
        'id': 1,
        'rj_code': 'RJ01699648',
        'title': 'Local folder',
        'root_path': '/album',
        'track_count': 1,
        'cover_source': 'localFile',
        'added_at': 1,
      });
      await db.upsertNetMeta(
        NetMeta(
          rjCode: 'RJ1699648',
          netTitle: 'Outdated',
          fetchedAt: DateTime(2020),
        ),
      );
      final library = LibraryProvider.forDatabase(db);
      await library.ready;
      var calls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            calls++;
            h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: {
                  'id': 1699648,
                  'source_id': 'RJ01699648',
                  'title': 'Current online title',
                  'circle': {'name': 'Current circle'},
                  'has_subtitle': true,
                  'translation_info': {'lang': 'CHI_HANS'},
                  'dl_count': 580,
                  'rate_average_2dp': 4.8,
                },
              ),
            );
          },
        ),
      );
      final api = KikoeruApiService(client: dio)..init('http://sync.test');
      final mirror = SyncMirror(api);
      final service = NetMetaService(
        mirror: mirror,
        db: db,
        onUpdated: library.reloadWorks,
      );
      final result = await service.getMeta('RJ01699648', forceRefresh: true);
      expect(result!.siteHasSubtitle, isTrue);
      expect(result.captionLanguage, 'CHI_HANS');
      expect(result.netDlCount, 580);
      expect(
        library.netMetaOf(library.works.single)!.netTitle,
        'Current online title',
      );
      await service.getMeta('RJ1699648');
      expect(calls, 1);
      expect(library.works.single.title, 'Local folder');
      mirror.dispose();
      api.close();
      library.dispose();
      await raw.close();
    },
  );

  test(
    'metadata outages preserve cached fields and DLsite fallback handles padded product codes',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (raw.isOpen) await raw.close();
      });
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      final db = LocalLibraryDatabase.fromDatabase(raw);
      final old = NetMeta(
        rjCode: 'RJ1699648',
        netTitle: 'Retained title',
        siteHasSubtitle: true,
        captionLanguage: 'CHI_HANT',
        fetchedAt: DateTime(2020),
      );
      await db.upsertNetMeta(old);
      final apiDio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) => h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: o.path.contains('/search/')
                    ? {'works': []}
                    : {'id': 1, 'title': 'wrong', 'source_id': 'RJ1'},
              ),
            ),
          ),
        );
      final api = KikoeruApiService(client: apiDio)
        ..init('http://offline.test');
      final mirror = SyncMirror(api);
      var dlFound = false;
      final dl = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              expect(o.queryParameters['product_id'], 'RJ01699648');
              h.resolve(
                Response(
                  requestOptions: o,
                  statusCode: 200,
                  data: dlFound
                      ? {
                          'RJ01699648': {
                            'work_name': 'DLsite title',
                            'maker_name': 'DL circle',
                            'dl_count': 123,
                          },
                        }
                      : {},
                ),
              );
            },
          ),
        );
      final service = NetMetaService(mirror: mirror, db: db, dlsiteClient: dl);
      final retained = await service.getMeta('RJ01699648', forceRefresh: true);
      expect(retained!.netTitle, old.netTitle);
      expect((await db.queryNetMeta('RJ1699648'))!.siteHasSubtitle, isTrue);
      dlFound = true;
      final fallback = await service.getMeta('RJ1699648', forceRefresh: true);
      expect(fallback!.source, 'dlsite');
      expect(fallback.siteHasSubtitle, isTrue);
      expect(fallback.captionLanguage, 'CHI_HANT');
      expect(fallback.netCircle, 'DL circle');
      expect(fallback.netDlCount, 123);
      mirror.dispose();
      api.close();
      dl.close();
      await raw.close();
    },
  );

  test(
    'new local subtitle confirmation checks actual audio names and normalizes padded keys',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (raw.isOpen) await raw.close();
      });
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      final db = LocalLibraryDatabase.fromDatabase(raw);
      await db.subtitles.upsert([
        SubtitleEntry(
          path: '/captions/a.lrc',
          name: '01.wav.lrc',
          directory: 'RJ1699648',
          sizeBytes: 30,
          modifiedAt: DateTime.now(),
          source: SubtitleSource.library,
          workKey: 'RJ01699648',
          matchKey: '01',
          originalName: '01.wav.lrc',
        ),
      ]);
      final provider = SubtitleLibraryProvider(
        dbProvider: () => db,
        collectSidecarNodes: () async => [],
      );
      await provider.refresh();
      final work = Work(
        id: 1,
        rjCode: 'RJ01699648',
        title: 'album',
        rootPath: '/album',
        trackCount: 1,
        addedAt: DateTime.now(),
      );
      provider.confirmLocalMatch(
        work,
        () async => [
          const FileNode(
            id: 1,
            workId: 1,
            isDirectory: false,
            name: '01.wav',
            relativePath: '01.wav',
            parentPath: '',
          ),
        ],
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(provider.labelForWork('RJ1699648'), '本地·已匹配');
      provider.dispose();
      await raw.close();
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      '200% title expansion exposes complete name in a narrow card $dark',
      (tester) async {
        const title =
            'Very long distinctive work title 翻译版本与原版的完整名称需要读到最后一段，不应只留下相同的开头。继续补充一段用于验证展开全名按钮。';
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: const Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 170,
                  child: BrowseWorkTitle(title: title),
                ),
              ),
            ),
          ),
        );
        expect(find.text('展开全名'), findsOneWidget);
        await tester.ensureVisible(find.text('展开全名'));
        await tester.tap(find.text('展开全名'));
        await tester.pump();
        final text = tester.widget<Text>(find.text(title));
        expect(text.maxLines, isNull);
        expect(find.text('收起标题'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'local search retains conditions and results across narrow/landscape reflow',
    (tester) async {
      late Database raw;
      late LibraryProvider library;
      await tester.runAsync(() async {
        raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 16,
          withBaseTables: true,
        );
        library = LibraryProvider.forDatabase(
          LocalLibraryDatabase.fromDatabase(raw),
        );
        await library.ready;
      });
      final api = KikoeruApiService()..init('http://fixture.test');
      final mirror = SyncMirror(api);
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme(null),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: const SearchScreen(initialOnline: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'missing-title');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('没有满足条件的作品'), findsOneWidget);
      tester.view.physicalSize = const Size(667, 375);
      await tester.pumpAndSettle();
      expect(find.text('没有满足条件的作品'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      library.dispose();
      mirror.dispose();
      api.close();
      await tester.runAsync(() => raw.close());
    },
  );

  testWidgets(
    'privacy store changes blur rendered content immediately and is reversible',
    (tester) async {
      final store = PrivacyModeStore.instance;
      await store.reloadForTest();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: store,
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 180,
                height: 140,
                child: PrivacyCoverBlur(child: ColoredBox(color: Colors.red)),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ImageFiltered), findsNothing);
      await store.setEnabled(true);
      await tester.pump();
      expect(find.byType(ImageFiltered), findsOneWidget);
      await store.setEnabled(false);
      await tester.pump();
      expect(find.byType(ImageFiltered), findsNothing);
    },
  );

  // ---- 008 网格全名弹层 ----

  Work gridWork(String title, String rj) => Work(
    id: rj.hashCode,
    rjCode: rj,
    title: title,
    rootPath: '/tmp/$rj',
    trackCount: 1,
    addedAt: DateTime(2026, 1, 1),
  );

  Widget gridHost(
    List<Work> works, {
    double scale = 1.0,
    void Function(Work work)? onTap,
  }) => MultiProvider(
    providers: [
      ChangeNotifierProvider<MirrorProvider>.value(
        value: SyncMirror(KikoeruApiService(client: Dio())),
      ),
      ChangeNotifierProvider<LibraryProvider>.value(value: _FakeLibrary(works)),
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
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Wrap(
            children: [
              for (final work in works)
                SizedBox(
                  width: 170,
                  child: EnhancedWorkCard(
                    key: ValueKey('card-${work.rjCode}'),
                    work: work,
                    onTap: onTap != null ? () => onTap(work) : () {},
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  testWidgets(
    '008 grid 170dp/200%: common CJK prefix + distinguishable suffix reaches '
    'the last character via modal from title and icon; neighbors do not reflow',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const prefix = '同人音声作品『夜のずっと先へ進んでいけない僕らは、いつか眠りにつく場所を探して歩き続ける';
      final works = [
        gridWork('$prefix——そして朝が来る』完整版', 'RJ900001'),
        gridWork('$prefix——それとも夜のまま』限定版', 'RJ900002'),
      ];
      await tester.pumpWidget(gridHost(works, scale: 2.0));
      await tester.pumpAndSettle();

      // 溢出才有「查看全名」动作（图标 + tooltip）。
      final iconFinder = find.byTooltip('查看全名');
      expect(iconFinder, findsNWidgets(2));

      // 邻卡基准坐标。
      final coverRects = [
        tester.getRect(find.byKey(const ValueKey('card-RJ900001'))),
        tester.getRect(find.byKey(const ValueKey('card-RJ900002'))),
      ];

      // 语义动作：实际标题进入可访问标签（可定位卡片），每卡一个命中目标。
      final playNode = tester.getSemantics(iconFinder.first);
      expect(playNode.label, contains(works[0].title));

      // 从第一张卡的标题文本（父级拦截区）打开全名弹层。
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('card-RJ900001')),
          matching: find.text(works[0].title),
        ),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('完整标题'), findsOneWidget);
      // 读到最后一字：完整原名以可复制文本出现。
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == works[0].title,
        ),
        findsOneWidget,
      );
      // 截断卡片文本与模态完整文本各含该后缀。
      expect(find.textContaining('そして朝が来る'), findsNWidgets(2));
      // 译名未提供时不显示译名区。
      expect(find.text('译名'), findsNothing);

      // 模态可滚动：向下拖动不异常。
      await tester.drag(find.text('完整标题'), const Offset(0, -60));
      await tester.pumpAndSettle();

      // 关闭后卡片不重排：邻卡坐标不变。
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const ValueKey('card-RJ900001'))),
        coverRects[0],
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('card-RJ900002'))),
        coverRects[1],
      );

      // 从图标（48dp 热区，同一外层 InkWell）打开第二张卡。
      await tester.tap(iconFinder.last);
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == works[1].title,
        ),
        findsOneWidget,
      );
      expect(find.textContaining('それとも夜のまま'), findsNWidgets(2));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 语义激活（读屏双击路径）：对唯一语义节点直接下发 tap 动作，
      // 再次打开第二张卡的弹层 —— 图标是惰性字形，动作唯一在容器节点。
      // ignore: deprecated_member_use
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        tester.getSemantics(iconFinder.last).id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == works[1].title,
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '008 grid: focus returns to the title action after closing the modal; '
    'short title has no action and taps go straight to detail',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var tapped = 0;
      final works = [
        gridWork(
          '『夜のずっと先へ進んでいけない僕らは、いつか眠りにつく場所を探して歩き続けるけるけるけるけるけるける』超長作品名稱用來測試溢出情境的完整呈現與譯名顯示',
          'RJ900003',
        ),
        gridWork('短名', 'RJ900004'),
      ];
      await tester.pumpWidget(gridHost(works, onTap: (_) => tapped++));
      await tester.pumpAndSettle();

      // 长标题有动作、短标题没有。
      expect(find.byTooltip('查看全名'), findsOneWidget);
      await tester.tap(find.byTooltip('查看全名'));
      await tester.pumpAndSettle();
      expect(find.text('完整标题'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 焦点回到标题动作（不落在页面根）。
      final focus = FocusManager.instance.primaryFocus;
      expect(focus, isNotNull);
      expect(
        find.ancestor(
          of: find.byWidget(focus!.context!.widget),
          matching: find.byKey(const ValueKey('card-RJ900003')),
        ),
        findsOneWidget,
        reason: '关闭弹层后焦点应回到标题动作',
      );

      // 键盘路径：焦点在标题动作上按 Enter 再次打开弹层。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('完整标题'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // 短标题直接进详情（父级 onTap），无额外动作。
      await tester.tap(find.text('短名'));
      await tester.pump();
      expect(tapped, 1);
      expect(find.byTooltip('查看全名'), findsOneWidget); // 仅长标题
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '008 grid: available translated title is shown and copyable in the modal',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final work = gridWork(
        '『夜のずっと先へ進んでいけない僕らは、いつか眠りにつく場所を探して歩き続けるけるけるけるけるけるける』超長作品名稱用來測試溢出情境的完整呈現與譯名顯示',
        'RJ900005',
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<MirrorProvider>.value(
              value: SyncMirror(KikoeruApiService(client: Dio())),
            ),
            ChangeNotifierProvider<LibraryProvider>.value(
              value: _FakeLibrary([work]),
            ),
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
            home: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 170,
                  child: BrowseWorkTitle(
                    title: work.title,
                    expand: BrowseTitleExpand.modal,
                    translatedTitle: '走向夜的尽头（中文译名）',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('查看全名'));
      await tester.pumpAndSettle();
      expect(find.text('译名'), findsOneWidget);
      expect(find.text('走向夜的尽头（中文译名）'), findsOneWidget);
      // 两个可复制字段都在模态里。
      expect(find.byType(SelectableText), findsNWidgets(2));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
