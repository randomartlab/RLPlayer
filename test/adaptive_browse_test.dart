import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/online_provider.dart';
import 'package:kiko_local/src/providers/review_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/providers/update_provider.dart';
import 'package:kiko_local/src/screens/audio_player_screen.dart';
import 'package:kiko_local/src/screens/main_screen.dart';
import 'package:kiko_local/src/screens/online_work_detail_screen.dart';
import 'package:kiko_local/src/screens/online_works_screen.dart';
import 'package:kiko_local/src/screens/work_detail_screen.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart'
    show OnlineWorksPage;
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/artwork_image.dart';
import 'package:kiko_local/src/widgets/compact_playback_bar.dart';
import 'package:kiko_local/src/widgets/desktop_shortcuts.dart';
import 'package:kiko_local/src/widgets/enhanced_work_card.dart';
import 'package:kiko_local/src/widgets/file_tree_controls.dart';
import 'package:kiko_local/src/widgets/file_tree_view.dart';
import 'package:kiko_local/src/widgets/main_bottom_navigation_bar.dart';
import 'package:kiko_local/src/widgets/mini_player_visibility.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'browse_refresh_regression_test.dart'
    show
        BrowseApi,
        BrowseCoverCache,
        BrowseMirror,
        BrowseSubtitles,
        fixtureWork;
import 'motion_behavior_test.dart' show audioFixture;

const _title = '测试播放队列';
const _prompt = '选择一部作品查看详情';
const _localScroll = PageStorageKey<String>('local_work_scroll');
const _onlineScroll = PageStorageKey<String>('online_work_scroll');

class _Catalogue extends BrowseApi {
  static final works = [
    fixtureWork,
    for (var i = 1; i < 28; i++)
      OnlineWork(id: 123456 + i, title: '线上试听 $i ${'长标题 ' * (i % 4)}'),
  ];

  @override
  Future<OnlineWorksPage> getWorksFiltered({
    int page = 1,
    int pageSize = 20,
    String order = 'release',
    String sort = 'desc',
    int? nsfw,
    int? subtitle,
  }) async => OnlineWorksPage(
    works: works,
    currentPage: 1,
    totalPages: 1,
    totalItems: works.length,
  );

  @override
  Future<OnlineWork> getWork(int id) async {
    details++;
    return works.firstWhere((work) => work.id == id);
  }

  @override
  Future<List<OnlineWork>> getFavorites({int page = 1}) async => [];
}

class _Library extends LibraryProvider {
  _Library(super.database, this.fixtureNodes) : super.forDatabase();

  final List<FileNode> fixtureNodes;

  @override
  Future<List<FileNode>> nodesOf(Work work) async =>
      work.onlineWorkId == null ? fixtureNodes : const [];
}

class _Routes extends MiniPlayerRouteObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

class _Fixture {
  _Fixture(this.tester);
  final WidgetTester tester;
  final navigator = GlobalKey<NavigatorState>();
  final routes = _Routes();
  late final UiSettingsProvider ui;
  final features = ValueNotifier<List<DisplayFeature>>([]);
  late final _Catalogue api;
  late final LibraryProvider library;
  late final MirrorProvider mirror;
  late final OnlineProvider online;

  Future<void> mount({
    double width = 840,
    double height = 770,
    bool large = false,
    EdgeInsets safe = EdgeInsets.zero,
    List<DisplayFeature> cuts = const [],
  }) async {
    SharedPreferences.setMockInitialValues({'pref_meta_enabled': false});
    ui = UiSettingsProvider();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    features.value = cuts;
    late Database raw;
    late LocalLibraryDatabase db;
    await tester.runAsync(() async {
      raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      db = LocalLibraryDatabase.fromDatabase(raw);
      final scanned = [
        for (var i = 0; i < 36; i++)
          ScannedWork(
            rjCode: i == 0 ? fixtureWork.rjCode : null,
            onlineWorkId: i == 0 ? fixtureWork.id : null,
            title: '本地试听 ${i.toString().padLeft(2, '0')} ${'长名 ' * (i % 4)}',
            rootPath: '/adaptive-fixture/$i',
            durationSeconds: 30,
            trackCount: 1,
            hasLyric: false,
            hasSubtitle: false,
            nodes: const [],
          ),
      ];
      await db.replaceAll(scanned);
      library = _Library(db, const [
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: true,
          name: '试听目录',
          relativePath: '试听目录',
          parentPath: '',
        ),
        FileNode(
          id: 2,
          workId: 1,
          isDirectory: false,
          name: '试听.mp3',
          relativePath: '试听目录/试听.mp3',
          parentPath: '试听目录',
          filePath: '/fixture/试听.mp3',
        ),
      ]);
      await library.ready;
      await library.toggleLike(fixtureWork.rjCode, fixtureWork.title);
    });
    api = _Catalogue()..init('http://fixture.test');
    mirror = BrowseMirror(api);
    online = OnlineProvider(mirror: mirror, library: library);
    CachedNetworkImageProvider.defaultCacheManager = BrowseCoverCache();
    final subtitles = BrowseSubtitles(db);
    final reviews = ReviewProvider(mirror, library);
    final updates = UpdateProvider(fetchLatest: () async => null);
    addTearDown(() async {
      features.dispose();
      updates.dispose();
      ui.dispose();
      reviews.dispose();
      subtitles.dispose();
      online.dispose();
      mirror.dispose();
      library.dispose();
      api.close();
      await raw.close();
    });
    await tester.pumpWidget(
      audioFixture(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: ui),
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
            ChangeNotifierProvider.value(value: online),
            ChangeNotifierProvider.value(value: updates),
            ChangeNotifierProvider.value(value: reviews),
            ChangeNotifierProvider<SubtitleLibraryProvider>.value(
              value: subtitles,
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            navigatorObservers: [routes],
            theme: AppTheme.lightTheme(null),
            builder: (context, child) =>
                ValueListenableBuilder<List<DisplayFeature>>(
                  valueListenable: features,
                  builder: (context, cuts, _) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      viewPadding: safe,
                      padding: safe,
                      displayFeatures: cuts,
                      textScaler: TextScaler.linear(large ? 2 : 1),
                      disableAnimations: true,
                    ),
                    child: DesktopShortcuts(
                      navigatorKey: navigator,
                      child: Builder(
                        builder: (context) => PlaybackBarHost(
                          routes: routes,
                          hasTrack: true,
                          rootLiquidGlass: context
                              .watch<UiSettingsProvider>()
                              .useLiquidGlass,
                          title: _title,
                          playing: true,
                          onOpen: () => AudioPlayerScreen.open(
                            navigator.currentState!,
                            context: context,
                          ),
                          onToggle: () {},
                          onNext: () {},
                          child: child!,
                        ),
                      ),
                    ),
                  ),
                ),
            home: const MainScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> resize(double width, {double? height}) async {
    tester.view.physicalSize = Size(
      width,
      height ?? tester.view.physicalSize.height,
    );
    await tester.pumpAndSettle();
  }

  Future<void> tab(int index) async {
    final rail = find.byType(NavigationRail);
    final spec = MainBottomNavigationBar.destinationSpecs[index];
    final target = rail.evaluate().isNotEmpty
        ? find
              .descendant(of: rail, matching: find.byIcon(spec.icon))
              .hitTestable()
              .first
        : find.descendant(
            of: find.byType(MainBottomNavigationBar),
            matching: find.text(spec.label),
          );
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
  }

  Future<void> close() => tester.pumpWidget(const SizedBox.shrink());
}

Finder _scroll(Key key, {bool offstage = false}) => find
    .descendant(
      of: find.byKey(key, skipOffstage: !offstage),
      matching: find.byType(Scrollable, skipOffstage: !offstage),
    )
    .first;

Finder _detailScroll(Finder detail) =>
    find.descendant(of: detail, matching: find.byType(Scrollable)).first;

Rect _dock(WidgetTester tester) =>
    tester.getRect(find.byType(CompactPlaybackBar));

Finder _visibleCards(WidgetTester tester, Finder cards, Key scrollKey) {
  final viewport = tester.getRect(find.byKey(scrollKey));
  final candidates = cards.evaluate().toSet();
  return find.byElementPredicate((element) {
    if (!candidates.contains(element)) return false;
    final box = element.renderObject! as RenderBox;
    return viewport.overlaps(box.localToGlobal(Offset.zero) & box.size);
  });
}

Future<void> _reveal(WidgetTester tester, Finder item, Finder scroll) async {
  await tester.scrollUntilVisible(item, 180, scrollable: scroll);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  testWidgets('599/600/839/840/1200 choose window navigation and one dock', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount(width: 599, height: 420, large: true);
    final dock = tester.state(find.byType(CompactPlaybackBar));
    for (final (width, rail, split) in [
      (599.0, false, false),
      (600.0, true, false),
      (839.0, true, false),
      (840.0, true, true),
      (1200.0, true, true),
    ]) {
      await fixture.resize(width, height: width == 600 ? 900 : 420);
      expect(find.byType(NavigationRail), rail ? findsOneWidget : findsNothing);
      final nav = find.byType(MainBottomNavigationBar);
      expect(nav, rail ? findsNothing : findsOneWidget);
      expect(find.text(_prompt), split ? findsOneWidget : findsNothing);
      expect(tester.state(find.byType(CompactPlaybackBar)), same(dock));
      expect(
        _dock(tester).bottom,
        rail ? 420.0 + (width == 600 ? 480 : 0) : tester.getTopLeft(nav).dy,
      );
      expect(
        tester.getRect(find.byKey(_onlineScroll)).bottom,
        closeTo(_dock(tester).top, .1),
      );
      if (width == 1200) {
        final body = tester
            .getRect(find.byKey(const ValueKey('browse-list-pane')))
            .expandToInclude(
              tester.getRect(find.byKey(const ValueKey('browse-detail-pane'))),
            );
        expect(body.width, 1040);
      }
    }
    await fixture.resize(599);
    await fixture.ui.setNavStyle(NavStyle.liquidGlass);
    await tester.pumpAndSettle();
    expect(
      _dock(tester).bottom,
      tester.getTopLeft(find.byType(MainBottomNavigationBar)).dy,
    );
    expect(
      tester.getRect(find.byKey(_onlineScroll)).bottom,
      closeTo(_dock(tester).top, .1),
    );
    expect(fixture.routes.pushes, 1);
    await fixture.close();
  });

  testWidgets('safe areas and both hinge axes bound real panes and actions', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    const safe = EdgeInsets.fromLTRB(26, 20, 30, 18);
    await fixture.mount(large: true, safe: safe);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(
      find.text(_prompt),
      findsNothing,
    ); // 840 minus rail and safe area cannot fit.
    await fixture.resize(840);
    const tightHinge = DisplayFeature(
      bounds: Rect.fromLTRB(406, 0, 434, 770),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.postureHalfOpened,
    );
    fixture.features.value = [tightHinge];
    await tester.pumpAndSettle();
    expect(find.text(_prompt), findsNothing);
    expect(
      tester.getRect(find.byKey(_onlineScroll)).overlaps(tightHinge.bounds),
      isFalse,
    );
    await fixture.resize(1200);
    const vertical = DisplayFeature(
      bounds: Rect.fromLTRB(555, 0, 585, 770),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.postureHalfOpened,
    );
    fixture.features.value = [vertical];
    await tester.pumpAndSettle();
    final list = tester.getRect(find.byKey(_onlineScroll));
    expect(list.left, greaterThan(safe.left));
    expect(list.right, lessThanOrEqualTo(vertical.bounds.left));
    expect(_dock(tester).left, greaterThanOrEqualTo(vertical.bounds.right));
    expect(_dock(tester).right, lessThanOrEqualTo(1200 - safe.right));
    await tester.tap(find.byType(OnlineWorkBrowserCard).first);
    await tester.pumpAndSettle();
    final detail = find.byType(OnlineWorkDetailScreen);
    final state = tester.state(detail);
    expect(
      tester.getRect(detail).left,
      greaterThanOrEqualTo(vertical.bounds.right),
    );
    final viewMode = find.text('逐层');
    await _reveal(tester, viewMode, _detailScroll(detail));
    await tester.tap(viewMode);
    await tester.pumpAndSettle();
    await _reveal(tester, find.text('目录 A'), _detailScroll(detail));
    await tester.tap(find.text('目录 A'));
    await tester.pumpAndSettle();
    final crumbs = find.byType(FileTreeBreadcrumbs);
    final tree = tester.element(find.byType(FileTreeToolbar));
    expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels.last, '目录 A');
    const horizontal = DisplayFeature(
      bounds: Rect.fromLTRB(0, 341, 1200, 369),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.postureHalfOpened,
    );
    fixture.features.value = [horizontal];
    await tester.pumpAndSettle();
    expect(tester.state(detail), same(state));
    await _reveal(tester, viewMode, _detailScroll(detail));
    expect(tester.element(find.byType(FileTreeToolbar)), same(tree));
    expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels.last, '目录 A');
    for (final rect in [
      tester.getRect(detail),
      tester.getRect(find.byType(NavigationRail)),
      _dock(tester),
    ]) {
      expect(rect.overlaps(horizontal.bounds), isFalse);
      expect(rect.bottom, lessThanOrEqualTo(770 - safe.bottom));
    }
    expect(fixture.routes.pushes, 1);
    await fixture.back();
    expect(detail, findsNothing);
    await fixture.close();
  });

  testWidgets(
    'local masonry anchor and selected file tree survive resize and tab switch',
    (tester) async {
      final fixture = _Fixture(tester);
      await fixture.mount(width: 812);
      await fixture.tab(1);
      final list = _scroll(_localScroll);
      final scroll = tester.state<ScrollableState>(list);
      scroll.position.jumpTo(630);
      await tester.pumpAndSettle();
      final cards = find.byType(EnhancedWorkCard);
      final anchor = tester
          .widget<EnhancedWorkCard>(
            _visibleCards(tester, cards, _localScroll).first,
          )
          .work
          .id;
      await fixture.resize(840);
      expect(tester.state<ScrollableState>(list), same(scroll));
      expect(
        _visibleCards(tester, find.byKey(ValueKey(anchor)), _localScroll),
        findsOneWidget,
      );
      final pick = cards.hitTestable().first;
      final work = tester.widget<EnhancedWorkCard>(pick).work;
      await tester.tap(pick);
      await tester.pumpAndSettle();
      final detail = find.byType(WorkDetailScreen);
      expect(tester.widget<WorkDetailScreen>(detail).work.id, work.id);
      final detailState = tester.state(detail);
      final tree = find.byType(FileTreeView);
      await _reveal(tester, find.text('逐层'), _detailScroll(detail));
      await tester.tap(find.text('逐层'));
      await tester.pumpAndSettle();
      await _reveal(tester, find.text('试听目录'), _detailScroll(detail));
      await tester.tap(find.text('试听目录'));
      await tester.pumpAndSettle();
      final treeState = tester.state(tree);
      final crumbs = find.byType(FileTreeBreadcrumbs);
      expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels.last, '试听目录');
      await fixture.resize(599);
      expect(find.byKey(_localScroll), findsNothing);
      expect(
        tester.state<ScrollableState>(_scroll(_localScroll, offstage: true)),
        same(scroll),
      );
      expect(tester.state(detail), same(detailState));
      expect(tester.state(tree), same(treeState));
      await fixture.resize(1200);
      await fixture.tab(0);
      expect(detail, findsNothing);
      await fixture.tab(1);
      expect(tester.state(detail), same(detailState));
      expect(tester.state(tree), same(treeState));
      expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels.last, '试听目录');
      expect(fixture.routes.pushes, 1);
      await fixture.back();
      expect(detail, findsNothing);
      expect(find.text(_prompt), findsOneWidget);
      expect(tester.state<ScrollableState>(list), same(scroll));
      await fixture.close();
    },
  );

  testWidgets(
    'home online and liked cards retain detail; media and other opens still route',
    (tester) async {
      final fixture = _Fixture(tester);
      await fixture.mount(width: 599);
      final detail = find.byType(OnlineWorkDetailScreen);
      final cards = find.byType(OnlineWorkBrowserCard);
      final onlineScroll = tester.state<ScrollableState>(
        _scroll(_onlineScroll),
      );
      await fixture.resize(800);
      onlineScroll.position.jumpTo(540);
      await tester.pumpAndSettle();
      final anchor = tester
          .widget<OnlineWorkBrowserCard>(
            cards.hitTestable(at: Alignment.topCenter).first,
          )
          .work
          .id;
      await fixture.resize(840);
      expect(
        tester.state<ScrollableState>(_scroll(_onlineScroll)),
        same(onlineScroll),
      );
      final anchored = find.byKey(ValueKey(anchor));
      expect(
        _visibleCards(tester, anchored, _onlineScroll),
        findsOneWidget,
        reason:
            'Work $anchor must remain visible after narrowing the actual wall.',
      );
      await fixture.resize(599);
      onlineScroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      final first = cards.first;
      // Request the existing InkWell focus, then exercise its keyboard action.
      final ink = find
          .descendant(of: first, matching: find.byType(InkWell))
          .first;
      final cover = find
          .descendant(of: ink, matching: find.byType(ArtworkImage))
          .first;
      final origin = Focus.of(tester.element(cover));
      origin.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      final state = tester.state(detail);
      await fixture.resize(840);
      expect(tester.state(detail), same(state));
      expect(fixture.api.details, 1);
      final dock = tester.state(find.byType(CompactPlaybackBar));
      await tester.tap(find.text(_title));
      await tester.pumpAndSettle();
      expect(find.byType(AudioPlayerScreen), findsOneWidget);
      expect(find.text(_title), findsNothing);
      await fixture.back();
      expect(tester.state(detail), same(state));
      expect(tester.state(find.byType(CompactPlaybackBar)), same(dock));
      await fixture.resize(599);
      if (Platform.isMacOS) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
      } else {
        await fixture.back();
      }
      expect(detail, findsNothing);
      expect(origin.hasPrimaryFocus, isTrue);
      await tester.tap(find.byTooltip('喜欢的在线作品'));
      await tester.pumpAndSettle();
      final likedScroll = tester.state<ScrollableState>(_scroll(_onlineScroll));
      await tester.tap(cards.first);
      await tester.pumpAndSettle();
      final likedState = tester.state(detail);
      await fixture.resize(599);
      await fixture.resize(840);
      expect(tester.state(detail), same(likedState));
      expect(
        tester.state<ScrollableState>(_scroll(_onlineScroll)),
        same(likedScroll),
      );
      expect(fixture.routes.pushes, 2);
      expect(find.text('下载全部', skipOffstage: false), findsOneWidget);
      final localVersion = find.text('打开本地版');
      await _reveal(tester, localVersion, _detailScroll(detail));
      await tester.tap(localVersion);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(find.byType(WorkDetailScreen), findsOneWidget);
      expect(fixture.routes.pushes, 2);
      await fixture.back();
      await tester.tap(find.byTooltip('喜欢的在线作品'));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(_scroll(_onlineScroll)),
        same(onlineScroll),
      );
      fixture.navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              Scaffold(body: OnlineWorkBrowserCard(work: fixtureWork)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(cards.first);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expect(fixture.routes.pushes, 4);
      await fixture.close();
    },
  );
}
