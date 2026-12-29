import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/online_provider.dart';

class FilterApi extends KikoeruApiService {
  final calls = <int>[];
  final requests = <({int? nsfw, int? subtitle})>[];
  @override
  Future<OnlineWorksPage> getPopularWorks({
    int page = 1,
    int pageSize = 20,
  }) async {
    calls.add(page);
    return OnlineWorksPage(
      works: [
        for (var i = (page - 1) * 12; i < page * 12 && i < 36; i++)
          OnlineWork(
            id: i + 1,
            title: 'work $i',
            nsfw: i.isOdd,
            hasSubtitle: i % 3 == 0,
            averageRating: i.toDouble(),
            release: DateTime(2026, 1, 1),
          ),
      ],
      currentPage: page,
      totalPages: 3,
      totalItems: 36,
    );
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
    requests.add((nsfw: nsfw, subtitle: subtitle));
    return const OnlineWorksPage(
      works: [],
      currentPage: 1,
      totalPages: 1,
      totalItems: 0,
    );
  }
}

class FilterMirror extends MirrorProvider {
  FilterMirror() : super(initialize: false);
  final fake = FilterApi();
  String owner = 'account-a';
  @override
  String get accountKey => owner;
  void changeAccount(String value) {
    owner = value;
    notifyListeners();
  }

  @override
  KikoeruApiService get api => fake;
  @override
  bool get initializing => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database raw;
  late LibraryProvider library;
  late FilterMirror mirror;
  late OnlineProvider online;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 15,
      withBaseTables: true,
    );
    library = LibraryProvider.forDatabase(
      LocalLibraryDatabase.fromDatabase(raw),
    );
    await library.ready;
    mirror = FilterMirror();
    online = OnlineProvider(mirror: mirror, library: library);
  });
  tearDown(() async {
    online.dispose();
    mirror.fake.close();
    mirror.dispose();
    library.dispose();
    await raw.close();
  });
  test(
    'hot list filters and sorts full capped pages instead of disabling controls',
    () async {
      await online.setMode(OnlineListMode.popular);
      expect(mirror.fake.calls, [1, 2, 3]);
      expect(online.totalPages, 2);
      await online.applyFilters(category: 1, order: 'rate_average_2dp');
      expect(online.mode, OnlineListMode.popular);
      expect(online.works.length, 18);
      expect(online.works.every((w) => !w.nsfw), isTrue);
      expect(online.works.first.id, 35);
      await online.applyFilters(category: 3, order: 'rate_average_2dp');
      expect(online.works.length, 12);
      expect(online.works.every((w) => w.hasSubtitle), isTrue);
      expect(mirror.fake.calls, [1, 2, 3]);
    },
  );
  test('all-site subtitle and age filters are sent to server', () async {
    await online.applyFilters(category: 3, order: 'release');
    expect(mirror.fake.requests.last.subtitle, 1);
    await online.applyFilters(category: 2, order: 'release');
    expect(mirror.fake.requests.last.nsfw, 1);
  });
  test(
    'switching accounts invalidates the ranked pool without changing host',
    () async {
      await online.setMode(OnlineListMode.popular);
      expect(mirror.fake.calls, [1, 2, 3]);
      mirror.changeAccount('account-b');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(mirror.fake.calls, [1, 2, 3, 1, 2, 3]);
      expect(online.loading, isFalse);
    },
  );
}
