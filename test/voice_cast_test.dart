import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/services/voice_cast.dart';
import 'package:kiko_local/src/services/net_meta_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';

class CastMirror extends MirrorProvider {
  CastMirror(this.client) : super(initialize: false);
  final KikoeruApiService client;
  @override
  KikoeruApiService get api => client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test(
    'CV parser only includes voice roles, supports new official and old markup',
    () {
      expect(
        voiceCastFromJson({
          'creators': [
            {
              'role': 'illust_by',
              'creators': [
                {'name': 'artist'},
              ],
            },
            {
              'role': 'voice_by',
              'creators': [
                {'name': '声优甲'},
                {'name': '声优乙'},
              ],
            },
          ],
        }),
        ['声优甲', '声优乙'],
      );
      expect(
        voiceCastFromHtml(
          '<div><dt>声優</dt><dd><a>声优甲</a><a>声优乙</a></dd></div><div><dt>イラスト</dt><dd><a>artist</a></dd></div>',
        ),
        ['声优甲', '声优乙'],
      );
      expect(
        voiceCastFromHtml(
          '<table><tr><th>声優</th><td><a>声优甲</a></td></tr></table>',
        ),
        ['声优甲'],
      );
    },
  );
  test(
    'one hit without CV fills from DLsite page, updates cached/local data and retains known CV on outage',
    () async {
      SharedPreferences.setMockInitialValues({});
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 16,
        withBaseTables: true,
      );
      final db = LocalLibraryDatabase.fromDatabase(raw);
      await raw.insert('works', {
        'id': 1,
        'rj_code': 'RJ0123456',
        'title': 'Local title',
        'root_path': '/cast',
        'track_count': 1,
        'cover_source': 'localFile',
        'added_at': 1,
      });
      await db.upsertNetMeta(
        NetMeta(
          rjCode: 'RJ123456',
          netTitle: 'Old title',
          fetchedAt: DateTime.now(),
        ),
      );
      final library = LibraryProvider.forDatabase(db);
      await library.ready;
      var unavailable = false;
      final requests = <String>[];
      final apiDio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) => h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: {
                  'id': 123456,
                  'source_id': 'RJ0123456',
                  'title': 'one title',
                  'vas': [],
                },
              ),
            ),
          ),
        );
      final api = KikoeruApiService(client: apiDio)..init('http://cast.test');
      final mirror = CastMirror(api);
      final dl = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              requests.add(o.uri.toString());
              h.resolve(
                Response(
                  requestOptions: o,
                  statusCode: 200,
                  data: unavailable
                      ? ''
                      : '<div><dt>声優</dt><dd><a>声优甲</a><a>声优乙</a></dd></div>',
                ),
              );
            },
          ),
        );
      final service = NetMetaService(
        mirror: mirror,
        db: db,
        dlsiteClient: dl,
        onUpdated: library.reloadWorks,
      );
      final fresh = await service.getMeta('RJ0123456');
      expect(fresh!.netVas, ['声优甲', '声优乙']);
      expect(library.netMetaOf(library.works.single)!.netVas, ['声优甲', '声优乙']);
      expect(library.works.single.vasNames, ['声优甲', '声优乙']);
      expect(library.works.single.title, 'Local title');
      expect(requests.single, contains('RJ123456.html'));
      unavailable = true;
      final retained = await service.getMeta('RJ123456', forceRefresh: true);
      expect(retained!.netVas, ['声优甲', '声优乙']);
      mirror.dispose();
      api.close();
      dl.close();
      library.dispose();
      await raw.close();
    },
  );
  test(
    'actual downloaded DLsite product markup contains the verified four CVs',
    () {
      final file = File('test/fixtures/dlsite_voice_cast_excerpt.html');
      expect(
        voiceCastFromHtml(file.readAsStringSync()),
        containsAll(['涼花みなせ', '琴音有波', '野上菜月', '陽向葵ゅか']),
      );
    },
  );
}
