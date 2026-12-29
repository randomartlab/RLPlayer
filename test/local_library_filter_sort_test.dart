import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/search_advanced.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/screens/my_screen.dart';
import 'package:kiko_local/src/screens/works_screen.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _aTitle = 'Alpha 甲作品';
const _bTitle = 'Beta 乙作品';
const _cTitle = 'Gamma 未识别';
const _dTitle = 'Delta 丙作品';

Future<({LibraryProvider library, Database raw, Directory dir})>
_openFixture() async {
  final dir = await Directory.systemTemp.createTemp('kiko_filter_sort_');
  final raw = await databaseFactoryFfi.openDatabase(p.join(dir.path, 'lib.db'));
  addTearDown(() async {
    if (raw.isOpen) await raw.close();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });
  await LocalLibraryDatabase.runMigrations(
    raw,
    from: 1,
    to: 16,
    withBaseTables: true,
  );
  final db = LocalLibraryDatabase.fromDatabase(raw);
  await db.replaceAll([
    ScannedWork(
      rjCode: 'RJ00000001',
      title: _aTitle,
      circleName: '社团A',
      vasNames: const ['声优1'],
      tags: const ['标签1'],
      rootPath: '/lib/rootA/RJ00000001',
      sourceRoot: '/lib/rootA',
      durationSeconds: 120,
      trackCount: 2,
      hasLyric: true,
      hasSubtitle: false,
      nsfw: false,
      nodes: const [],
    ),
    ScannedWork(
      rjCode: 'RJ00000002',
      title: _bTitle,
      circleName: '社团B',
      vasNames: const ['声优2'],
      tags: const ['标签2'],
      rootPath: '/lib/rootB/RJ00000002',
      sourceRoot: '/lib/rootB',
      durationSeconds: 300,
      trackCount: 5,
      hasLyric: false,
      hasSubtitle: false,
      nsfw: true,
      nodes: const [],
    ),
    ScannedWork(
      title: _cTitle,
      tags: const ['标签1'],
      rootPath: '/lib/rootA/散装',
      sourceRoot: '/lib/rootA',
      durationSeconds: 60,
      trackCount: 1,
      hasLyric: false,
      hasSubtitle: true,
      nodes: const [],
    ),
    ScannedWork(
      rjCode: 'RJ00000003',
      title: _dTitle,
      rootPath: '/lib/rootB/RJ00000003',
      sourceRoot: '/lib/rootB',
      durationSeconds: null,
      trackCount: 8,
      hasLyric: false,
      hasSubtitle: false,
      nodes: const [],
    ),
  ]);
  final addedAtByRoot = <String, int>{
    '/lib/rootA/RJ00000001': 1000,
    '/lib/rootB/RJ00000002': 2000,
    '/lib/rootA/散装': 3000,
    '/lib/rootB/RJ00000003': 1500,
  };
  for (final entry in addedAtByRoot.entries) {
    await raw.update(
      'works',
      {'added_at': entry.value},
      where: 'root_path=?',
      whereArgs: [entry.key],
    );
  }
  await db.upsertNetMeta(
    NetMeta(
      rjCode: 'RJ00000001',
      netRelease: DateTime(2024, 1, 1),
      netRateAverage: 3.5,
      netRateCount: 50,
      netDlCount: 500,
      fetchedAt: DateTime.now(),
    ),
  );
  await db.upsertNetMeta(
    NetMeta(
      rjCode: 'RJ00000002',
      netCircle: '网络社团B',
      netVas: const ['网络声优'],
      netTags: const ['标签2', '标签3'],
      netRelease: DateTime(2025, 1, 1),
      netRateAverage: 4.6,
      netRateCount: 120,
      netDlCount: 2000,
      siteHasSubtitle: true,
      fetchedAt: DateTime.now(),
    ),
  );
  final library = LibraryProvider.forDatabase(db);
  await library.ready;
  await library.toggleLike('RJ00000002', _bTitle);
  return (library: library, raw: raw, dir: dir);
}

List<String> _titles(LibraryProvider library) =>
    library.visibleWorks.map((w) => w.title).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'visibleWorks applies all filters and clearFilters resets them',
    () async {
      final fixture = await _openFixture();
      final library = fixture.library;

      expect(_titles(library), [_aTitle, _bTitle, _dTitle, _cTitle]);

      await library.setFilterIdentified(LocalIdentifiedFilter.unident);
      expect(_titles(library), [_cTitle]);
      await library.setFilterIdentified(LocalIdentifiedFilter.identified);
      expect(_titles(library), [_aTitle, _bTitle, _dTitle]);
      await library.clearFilters();

      await library.setFilterSourceFolder('rootA');
      expect(_titles(library), [_aTitle, _cTitle]);
      await library.setFilterSourceFolder(null);

      await library.setFilterLikedOnly(true);
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterHasLyric(true);
      expect(_titles(library), [_aTitle]);
      await library.clearFilters();

      await library.setFilterHasSubtitle(true);
      expect(_titles(library), [_bTitle, _cTitle]);
      await library.clearFilters();

      await library.setFilterCircle('社团A');
      expect(_titles(library), [_aTitle]);
      await library.clearFilters();
      await library.setFilterCircle('网络社团B');
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterVas('网络声优');
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.toggleFilterTag('标签3');
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterSourceFolder('rootA');
      await library.toggleFilterTag('标签1');
      expect(_titles(library), [_aTitle, _cTitle]);
      await library.clearFilters();

      await library.setFilterAdvanced(
        const SearchAdvanced(minRating: 4, age: AgeFilter.all, minSales: 0),
      );
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterAdvanced(
        const SearchAdvanced(minRating: 0, age: AgeFilter.r18, minSales: 0),
      );
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterAdvanced(
        const SearchAdvanced(minRating: 0, age: AgeFilter.all, minSales: 1000),
      );
      expect(_titles(library), [_bTitle]);
      await library.clearFilters();

      await library.setFilterAdvanced(
        const SearchAdvanced(minRating: 0, age: AgeFilter.sfw, minSales: 0),
      );
      expect(_titles(library), [_aTitle, _dTitle, _cTitle]);
      await library.clearFilters();

      await library.setFilterIdentified(LocalIdentifiedFilter.unident);
      await library.setFilterSourceFolder('rootA');
      await library.setFilterCircle('社团A');
      await library.setFilterLikedOnly(true);
      await library.setFilterHasLyric(true);
      await library.setFilterHasSubtitle(true);
      await library.toggleFilterTag('标签1');
      expect(library.hasActiveFilters, isTrue);
      expect(library.activeFilterCount, 7);
      await library.clearFilters();
      expect(library.hasActiveFilters, isFalse);
      expect(library.activeFilterCount, 0);
      expect(library.filterIdentified, LocalIdentifiedFilter.all);
      expect(library.filterSourceFolder, isNull);
      expect(library.filterCircle, isNull);
      expect(library.filterVas, isNull);
      expect(library.filterTags, isEmpty);
      expect(library.filterLikedOnly, isFalse);
      expect(library.filterHasLyric, isFalse);
      expect(library.filterHasSubtitle, isFalse);
      expect(library.filterAdvanced.isActive, isFalse);
      expect(library.visibleWorks, hasLength(4));

      library.dispose();
    },
  );

  test(
    'sort supports all dimensions with deterministic tie-breakers',
    () async {
      final fixture = await _openFixture();
      final library = fixture.library;

      await library.setSortBy(WorkSortBy.title);
      expect(_titles(library), [_aTitle, _bTitle, _dTitle, _cTitle]);
      await library.setSortDescending(false);
      expect(_titles(library), [_cTitle, _dTitle, _bTitle, _aTitle]);
      await library.setSortDescending(true);

      await library.setSortBy(WorkSortBy.addedAt);
      expect(_titles(library), [_cTitle, _bTitle, _dTitle, _aTitle]);

      await library.setSortBy(WorkSortBy.rjCode);
      expect(_titles(library), [_aTitle, _bTitle, _dTitle, _cTitle]);

      await library.setSortBy(WorkSortBy.duration);
      expect(_titles(library), [_bTitle, _aTitle, _cTitle, _dTitle]);

      await library.setSortBy(WorkSortBy.trackCount);
      expect(_titles(library), [_dTitle, _bTitle, _aTitle, _cTitle]);

      for (final sort in const [
        WorkSortBy.netRelease,
        WorkSortBy.netRating,
        WorkSortBy.netDlCount,
        WorkSortBy.netRateCount,
      ]) {
        await library.setSortBy(sort);
        expect(_titles(library), [
          _bTitle,
          _aTitle,
          _dTitle,
          _cTitle,
        ], reason: '排序 $sort');
      }

      library.dispose();
    },
  );

  testWidgets('WorksScreen 筛选面板与清除筛选同步卡片列表', (tester) async {
    late LibraryProvider library;
    await tester.runAsync(() async {
      library = (await _openFixture()).library;
      await PrivacyModeStore.instance.reloadForTest();
    });
    final subtitles = SubtitleLibraryProvider(
      dbProvider: () => library.database,
      collectSidecarNodes: () async => const [],
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryProvider>.value(value: library),
          ChangeNotifierProvider<SubtitleLibraryProvider>.value(
            value: subtitles,
          ),
          ChangeNotifierProvider<PrivacyModeStore>.value(
            value: PrivacyModeStore.instance,
          ),
          ChangeNotifierProvider<MirrorProvider>.value(
            value: MirrorProvider(initialize: false),
          ),
        ],
        child: const MaterialApp(home: WorksScreen()),
      ),
    );
    await tester.pump();
    expect(find.text('4 个作品'), findsOneWidget);

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    expect(find.text('识别状态'), findsOneWidget);
    await tester.tap(find.text('未识别'));
    await tester.pump();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(find.text('1 个作品'), findsOneWidget);
    expect(find.text(_cTitle), findsWidgets);
    expect(find.text(_aTitle), findsNothing);

    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(find.text('4 个作品'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    subtitles.dispose();
    library.dispose();
  });

  testWidgets('LocalIdentificationScreen 默认未识别视角并带排序/筛选入口', (tester) async {
    late LibraryProvider library;
    await tester.runAsync(() async {
      library = (await _openFixture()).library;
      await PrivacyModeStore.instance.reloadForTest();
    });
    final subtitles = SubtitleLibraryProvider(
      dbProvider: () => library.database,
      collectSidecarNodes: () async => const [],
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryProvider>.value(value: library),
          ChangeNotifierProvider<SubtitleLibraryProvider>.value(
            value: subtitles,
          ),
          ChangeNotifierProvider<PrivacyModeStore>.value(
            value: PrivacyModeStore.instance,
          ),
          ChangeNotifierProvider<MirrorProvider>.value(
            value: MirrorProvider(initialize: false),
          ),
        ],
        child: const MaterialApp(home: LocalIdentificationScreen()),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(library.filterIdentified, LocalIdentifiedFilter.unident);
    expect(find.text(_cTitle), findsWidgets);
    expect(find.byTooltip('排序'), findsOneWidget);
    expect(find.byTooltip('筛选'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    subtitles.dispose();
    library.dispose();
  });
}
