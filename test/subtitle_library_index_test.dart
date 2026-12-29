import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart' show FileNode;
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_library_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 字幕库索引表（v13）与服务层的联动（m2_03 的验收点）。
///
/// 表建好不等于有用，"有索引"的真实含义是：**索引与磁盘不漂移**。
/// 这里的重点全是围绕你会怎么用它——导入后要立刻能查到、你在文件
/// 管理器里手工丢进去/删掉的文件下次进列表必须同步、改名后旧名字
/// 不能再被匹配命中。
void main() {
  sqfliteFfiInit();

  late Directory root;
  late Database raw;
  late LocalLibraryDatabase db;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('rl_sublib_idx');
    SharedPreferences.setMockInitialValues({
      subtitleLibraryRootOverrideKey: root.path,
    });
    raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
    db = LocalLibraryDatabase.fromDatabase(raw);
  });
  tearDown(() async {
    await raw.close();
    await root.delete(recursive: true);
  });

  Future<File> seedOutside(String rel, String content) async {
    final file = File(p.join(root.path, '_inbox', rel));
    await file.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  Future<File> seedInLibrary(String rel, String content) async {
    final file = File(p.join(root.path, rel));
    await file.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  group('扫盘即同步索引', () {
    test('listLibraryEntries(db:) 把磁盘条目整表写入索引', () async {
      await seedInLibrary('RJ1000001/a.lrc', '[00:00.00]a');
      await seedInLibrary('RJ1000001/b.srt', 'b');
      final entries = await listLibraryEntries(db: db);
      expect(entries.length, 2);
      final rows = await db.querySubtitleEntries();
      expect(rows.length, 2);
      expect(rows.map((e) => e.name).toSet(), {'a.lrc', 'b.srt'});
      expect(rows.every((e) => e.source == SubtitleSource.library), isTrue);
    });

    test('不传 db 时只扫盘，不碰索引（服务层可独立于 DB 使用）', () async {
      await seedInLibrary('a.lrc', 'x');
      await db.replaceSubtitleEntries([
        SubtitleEntry(
          path: '/stale/x.lrc',
          name: 'x.lrc',
          directory: '',
          sizeBytes: 1,
          modifiedAt: DateTime(2026),
          source: SubtitleSource.library,
          workKey: null,
          matchKey: 'x',
        ),
      ]);
      final entries = await listLibraryEntries();
      expect(entries.length, 1);
      // 索引里那条陈旧数据没被动过——整表替换只发生在传了 db 的那次调用。
      expect((await db.querySubtitleEntries()).single.path, '/stale/x.lrc');
    });

    test('你在文件管理器里手工丢进库目录的字幕，下次扫盘进行并', () async {
      await seedInLibrary('RJ1000002/a.lrc', 'a');
      await listLibraryEntries(db: db);
      expect((await db.querySubtitleEntries()).length, 1);

      // 手工补一个文件（不经过 App 的任何导入入口）。
      await seedInLibrary('RJ1000002/handmade.srt', 'hand');
      await listLibraryEntries(db: db);
      final rows = await db.querySubtitleEntries();
      expect(rows.map((e) => e.name).toSet(), {'a.lrc', 'handmade.srt'});
    });

    test('手工删掉的文件不留残行（否则列表挂一条打不开的死条目）', () async {
      await seedInLibrary('RJ1000003/a.lrc', 'a');
      await seedInLibrary('RJ1000003/b.lrc', 'b');
      await listLibraryEntries(db: db);
      expect((await db.querySubtitleEntries()).length, 2);

      File(p.join(root.path, 'RJ1000003', 'b.lrc')).deleteSync();
      await listLibraryEntries(db: db);
      expect((await db.querySubtitleEntries()).map((e) => e.name), ['a.lrc']);
    });

    test('库目录被清空 → 索引也空，不残留', () async {
      await seedInLibrary('RJ1000004/a.lrc', 'a');
      await listLibraryEntries(db: db);
      Directory(p.join(root.path, 'RJ1000004')).deleteSync(recursive: true);
      await listLibraryEntries(db: db);
      expect(await db.querySubtitleEntries(), isEmpty);
      var stats = await libraryIndexStats(db);
      expect(stats.count, 0);
    });
  });

  group('导入即时可查（不必重扫）', () {
    test('单文件导入后索引立即可查', () async {
      final src = await seedOutside('RJ1000011/track01.lrc', '[00:01.00]第一句');
      final entry = await adoptIntoLibrary(src.path, db: db);
      final rows = await db.querySubtitleEntries();
      expect(rows.map((e) => e.path), [entry.path]);
      expect(rows.single.workKey, 'RJ1000011');
      expect(rows.single.matchKey, 'track01');
    });

    test('importFiles 多条导入逐条进表', () async {
      final a = await seedOutside('RJ1000012/a.lrc', 'a');
      final b = await seedOutside('RJ1000012/b.lrc', 'b');
      final result = await importFiles([a.path, b.path], db: db);
      expect(result.count, 2);
      expect((await db.querySubtitleEntries()).length, 2);
    });

    test('importFolder 保留层级后，索引里 directory/relative_path 也对', () async {
      await seedOutside('RJ1000013/AudioWorks/a.lrc', 'a');
      await seedOutside('RJ1000013/AudioWorks/deep/b.srt', 'b');
      final result = await importFolder(
        p.join(root.path, '_inbox', 'RJ1000013'),
        db: db,
      );
      expect(result.count, 2);
      final rows = await db.querySubtitleEntries();
      expect(rows.map((e) => e.relativePath).toSet(), {
        'RJ1000013/AudioWorks/a.lrc',
        'RJ1000013/AudioWorks/deep/b.srt',
      });
      // folder 精确一层：深目录那条不该出现在当前层。
      final topLevel = await libraryEntriesFromIndex(
        db,
        folder: 'RJ1000013/AudioWorks',
      );
      expect(topLevel.map((e) => e.name), ['a.lrc']);
    });

    test('importText 落库并行进表', () async {
      final result = await importText(
        content: '[00:00.00]手工',
        name: 'RJ1000014 手打',
        db: db,
      );
      expect(result.count, 1);
      final rows = await db.querySubtitleEntries();
      expect(rows.single.name, 'RJ1000014 手打.lrc');
      expect(rows.single.workKey, 'RJ1000014');
    });

    test('索引查询按作品号命中（层级浏览的入口条件）', () async {
      final a = await seedOutside('RJ1000015/a.lrc', 'a');
      final b = await seedOutside('RJ2000015/b.lrc', 'b');
      await importFiles([a.path, b.path], db: db);
      final rows = await libraryEntriesFromIndex(db, workKey: 'RJ1000015');
      expect(rows.map((e) => e.name), ['a.lrc']);
    });

    test('索引查询关键词命中文件名与路径', () async {
      final a = await seedOutside('RJ1000016/track01.lrc', 'a');
      final b = await seedOutside('RJ1000017/other.srt', 'b');
      await importFiles([a.path, b.path], db: db);
      expect((await libraryEntriesFromIndex(db, keyword: 'track01')).length, 1);
      expect(
        (await libraryEntriesFromIndex(db, keyword: 'RJ1000017')).length,
        1,
      );
    });
  });

  group('改名/移动/删除与索引一致', () {
    test('改名后旧 path 离表、旧基础名不再被匹配命中', () async {
      final src = await seedOutside('RJ1000021/track01.lrc', 'a');
      final entry = await adoptIntoLibrary(src.path, db: db);
      final renamed = await renameEntry(entry, '第一回', db: db);

      final rows = await db.querySubtitleEntries();
      expect(rows.map((e) => e.path), [renamed.path], reason: '旧行已删');
      expect(rows.single.name, '第一回.lrc');
      expect(rows.single.matchKey, '第一回');
      // 关键：改名会改 match_key，旧基础名必须查不到，否则字幕匹配会
      // 命中一个已经不存在的内容名。
      expect(await db.querySubtitleEntriesByMatchKey('track01'), isEmpty);
      expect((await db.querySubtitleEntriesByMatchKey('第一回')).length, 1);
    });

    test('移动后目录列更新，且能按新目录查到', () async {
      final src = await seedOutside('RJ1000022/a.lrc', 'a');
      final entry = await adoptIntoLibrary(src.path, db: db);
      final moved = await moveEntry(entry, '已解析', db: db);

      expect((await db.querySubtitleEntries()).single.path, moved.path);
      final rows = await libraryEntriesFromIndex(db, folder: '已解析');
      expect(rows.map((e) => e.name), ['a.lrc']);
      expect(await libraryEntriesFromIndex(db, folder: 'RJ1000022'), isEmpty);
    });

    test('删除后行消失，索引统计跟着降', () async {
      final a = await seedOutside('RJ1000023/a.lrc', 'a');
      final b = await seedOutside('RJ1000023/b.lrc', 'b');
      final result = await importFiles([a.path, b.path], db: db);
      expect((await libraryIndexStats(db)).count, 2);

      await deleteEntry(result.imported.first, db: db);
      final rows = await db.querySubtitleEntries();
      expect(rows.length, 1);
      expect((await libraryIndexStats(db)).count, 1);
    });

    test('条目已不在磁盘时删除它也要清行（点了早已手工删掉的条目）', () async {
      final a = await seedOutside('RJ1000024/a.lrc', 'a');
      final entry = await adoptIntoLibrary(a.path, db: db);
      expect((await db.querySubtitleEntries()).length, 1);

      File(entry.path).deleteSync(); // 手工删掉文件，行还留着
      final removed = await deleteEntry(entry, db: db);
      expect(removed, isFalse, reason: '文件本来就不在，没有"删成功"这回事');
      expect(await db.querySubtitleEntries(), isEmpty, reason: '但残行必须清掉');
    });

    test('批量删除逐条同步，不整表重扫', () async {
      final a = await seedOutside('RJ1000025/a.lrc', 'a');
      final b = await seedOutside('RJ1000025/b.lrc', 'b');
      final c = await seedOutside('RJ1000025/c.lrc', 'c');
      final result = await importFiles([a.path, b.path, c.path], db: db);
      final removed = await deleteEntries(
        result.imported.take(2).toList(),
        db: db,
      );
      expect(removed.length, 2);
      expect((await db.querySubtitleEntries()).map((e) => e.name), ['c.lrc']);
    });

    test('sidecar 条目即使传了 db 也不进索引表', () async {
      final music = await seedInLibrary('music/a.lrc', 'a');
      final side = sidecarEntries([
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: false,
          name: 'a.mp3',
          relativePath: 'a.mp3',
          parentPath: '',
          filePath: p.join(root.path, 'music', 'a.mp3'),
          lyricPath: music.path,
        ),
      ]);
      expect(side.length, 1);
      // 走一遍删除入口：sidecar 不该动表，也不该动用户音频目录里的文件。
      expect(await deleteEntry(side.single, db: db), isFalse);
      expect(await db.querySubtitleEntries(), isEmpty);
      expect(await music.exists(), isTrue);
    });
  });

  group('按音轨找字幕走索引（T-B06 前置）', () {
    test('match_key 命中中央库条目，跨容器同名也命中', () async {
      final a = await seedOutside('RJ1000031/歌名.mp3.lrc', 'a');
      await adoptIntoLibrary(a.path, db: db);
      final candidates = await db.querySubtitleEntriesByMatchKey('歌名');
      expect(candidates.map((e) => e.name), ['歌名.mp3.lrc']);
      expect(matchLibraryEntryFor('歌名.mp4', candidates)?.name, '歌名.mp3.lrc');
    });

    test('索引里没有的名字返回空，不兜底给一条错的', () async {
      final a = await seedOutside('RJ1000032/别的.srt', 'a');
      await adoptIntoLibrary(a.path, db: db);
      expect(await db.querySubtitleEntriesByMatchKey('不存在'), isEmpty);
      expect(
        matchLibraryEntryFor('不存在.mp3', await db.querySubtitleEntries()),
        isNull,
      );
    });
  });
}
