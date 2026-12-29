import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'completed rescan keeps work/node IDs, manual RJ, history and playlist references',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalLibraryDatabase.runMigrations(
        raw,
        from: 1,
        to: 14,
        withBaseTables: true,
      );
      final db = LocalLibraryDatabase.fromDatabase(raw);
      ScannedWork work(String title) => ScannedWork(
        title: title,
        rootPath: '/music/album',
        durationSeconds: 5,
        trackCount: 1,
        hasLyric: false,
        hasSubtitle: false,
        nodes: const [
          ScannedNode(
            isDirectory: false,
            name: 'track01.m4a',
            relativePath: 'track01.m4a',
            parentPath: '',
            filePath: '/music/album/track01.m4a',
          ),
        ],
      );
      await db.replaceAll([work('before')]);
      final original = (await db.queryWorks()).single;
      final node = (await db.queryNodes(original.id)).single;
      await raw.update(
        'works',
        {'rj_code': 'RJ123456'},
        where: 'id=?',
        whereArgs: [original.id],
      );
      await raw.insert('play_history', {
        'track_key': 'node_${node.id}',
        'node_id': node.id,
        'work_id': original.id,
        'track_title': node.name,
        'work_title': 'before',
        'position_ms': 1234,
        'duration_ms': 5000,
        'updated_at': 1,
      });
      await raw.insert('playlists', {'name': 'saved', 'created_at': 1});
      await raw.insert('playlist_items', {
        'playlist_id': 1,
        'work_id': original.id,
        'node_id': node.id,
        'track_key': 'node_${node.id}',
        'track_title': node.name,
        'sort_index': 0,
      });
      await db.replaceAll([work('after')]);
      final rescanned = (await db.queryWorks()).single;
      expect(rescanned.id, original.id);
      expect(rescanned.rjCode, 'RJ123456');
      expect((await db.queryNodes(original.id)).single.id, node.id);
      expect((await raw.query('play_history')).single['position_ms'], 1234);
      expect((await raw.query('playlist_items')).single['node_id'], node.id);
      await raw.close();
    },
  );
  test('v14 upgrade preserves work/node IDs and subtitle index', () async {
    final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 14,
      withBaseTables: true,
    );
    await raw.insert('works', {
      'id': 20,
      'title': 'before',
      'root_path': '/kept',
      'track_count': 1,
      'added_at': 1,
    });
    await raw.insert('file_nodes', {
      'id': 40,
      'work_id': 20,
      'is_directory': 0,
      'name': 'a.m4a',
      'relative_path': 'a.m4a',
      'parent_path': '',
    });
    await raw.insert('subtitle_entries', {
      'path': '/kept/a.lrc',
      'name': 'a.lrc',
      'work_key': 'RJ123456',
    });
    await LocalLibraryDatabase.runMigrations(raw, from: 14, to: 15);
    expect((await raw.query('works')).single['id'], 20);
    expect((await raw.query('file_nodes')).single['id'], 40);
    expect(
      (await raw.query('subtitle_entries')).single['work_key'],
      'RJ123456',
    );
    await raw.update('works', {'online_work_id': 991});
    expect(
      (await LocalLibraryDatabase.fromDatabase(
        raw,
      ).queryWork(20))!.onlineWorkId,
      991,
    );
    await raw.close();
  });
}
