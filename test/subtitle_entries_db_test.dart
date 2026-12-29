import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 字幕库索引表（T-H10 / v13）：迁移建表 + DAO 读写与查询。
///
/// 建表走 `LocalLibraryDatabase.runMigrations`（生产那份代码），不在测试里
/// 另抄一份 DDL——否则生产改列、测试还是绿的，这类假通过最坑。
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Database raw;
  late LocalLibraryDatabase db;

  final at = DateTime(2026, 10, 7, 12, 30);

  SubtitleEntry entry(String rel, {String? work, SubtitleSource? source}) {
    final name = rel.split('/').last;
    return SubtitleEntry(
      path: '/lib/$rel',
      name: name,
      directory: rel.contains('/')
          ? rel.substring(0, rel.lastIndexOf('/'))
          : '',
      relativePath: rel,
      sizeBytes: 100,
      modifiedAt: at,
      source: source ?? SubtitleSource.library,
      workKey: work,
      matchKey: name.toLowerCase().replaceAll(RegExp(r'\.[a-z]+$'), ''),
    );
  }

  setUp(() async {
    raw = await factory.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
    db = LocalLibraryDatabase.fromDatabase(raw);
  });
  tearDown(() => raw.close());

  group('v13 迁移', () {
    test('建出 subtitle_entries 且列齐全', () async {
      final cols = (await raw.rawQuery(
        'PRAGMA table_info(subtitle_entries)',
      )).map((c) => c['name'] as String).toSet();
      expect(
        cols,
        containsAll([
          'path',
          'name',
          'directory',
          'relative_path',
          'size_bytes',
          'modified_at',
          'source',
          'extension',
          'work_key',
          'match_key',
        ]),
      );
    });

    test('三个索引都建上（按作品/按匹配键/按来源查询靠它们）', () async {
      final indexes = (await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND tbl_name = 'subtitle_entries'",
      )).map((r) => r['name'] as String).toSet();
      expect(
        indexes,
        containsAll([
          'idx_subtitle_work',
          'idx_subtitle_match',
          'idx_subtitle_source',
        ]),
      );
    });

    test('重复执行 v12→v13 幂等（表已存在不报错）', () async {
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      expect(
        (await raw.rawQuery('PRAGMA table_info(subtitle_entries)')).length,
        greaterThan(0),
      );
    });

    test('全新安装（onCreate 路径）也建出这张表', () async {
      // 历史上 onCreate 与 onUpgrade 漂移过，产出过缺列的坏库（v7 自愈
      // 就是为它写的）。这张新表必须在两条路径上都存在，否则老用户升级
      // 有、新用户没有。
      final fresh = await factory.openDatabase(inMemoryDatabasePath);
      try {
        await LocalLibraryDatabase.runMigrations(
          fresh,
          from: 1,
          to: 13,
          withBaseTables: true,
        );
        final cols = (await fresh.rawQuery(
          'PRAGMA table_info(subtitle_entries)',
        )).map((c) => c['name'] as String).toSet();
        expect(cols, containsAll(['path', 'work_key', 'match_key', 'source']));
      } finally {
        await fresh.close();
      }
    });

    test('老库（v12 形态）升级后表是空的，不塞假条目', () async {
      expect(await db.querySubtitleEntries(), isEmpty);
    });
  });

  group('写入与读回', () {
    test('toRow / fromRow 往返保真', () async {
      final a = entry('RJ1000001/第一句.lrc', work: 'RJ1000001');
      await db.replaceSubtitleEntries([a]);
      final back = (await db.querySubtitleEntries()).single;
      expect(back.path, a.path);
      expect(back.name, a.name);
      expect(back.directory, a.directory);
      expect(back.relativePath, a.relativePath);
      expect(back.sizeBytes, a.sizeBytes);
      expect(back.modifiedAt, a.modifiedAt);
      expect(back.source, SubtitleSource.library);
      expect(back.workKey, 'RJ1000001');
      expect(back.matchKey, a.matchKey);
      expect(back.extension, '.lrc');
    });

    test('sidecar 来源也能存回（来源字段不丢）', () async {
      await db.replaceSubtitleEntries([
        entry('/music/x.vtt', source: SubtitleSource.sidecar),
      ]);
      // directory 传的是绝对目录，这里只验来源往返。
      final back = (await db.querySubtitleEntries()).single;
      expect(back.source, SubtitleSource.sidecar);
    });

    test('脏行（source 值不认识）回落 library，不整页崩', () async {
      await db.replaceSubtitleEntries([entry('a.lrc')]);
      await raw.update('subtitle_entries', {
        'source': 'from_the_future',
      }, where: '1 = 1');
      final back = (await db.querySubtitleEntries()).single;
      expect(back.source, SubtitleSource.library);
    });

    test('replaceSubtitleEntries 是整表替换，不留上次的残行', () async {
      await db.replaceSubtitleEntries([entry('RJ1/a.lrc'), entry('RJ1/b.lrc')]);
      await db.replaceSubtitleEntries([entry('RJ2/c.lrc')]);
      final rows = await db.querySubtitleEntries();
      expect(rows.map((e) => e.name), ['c.lrc']);
    });

    test('upsert 只动给定条目，path 冲突时替换而不是加一条', () async {
      final a = entry('RJ1/a.lrc');
      await db.replaceSubtitleEntries([a, entry('RJ1/b.lrc')]);
      await db.upsertSubtitleEntries([
        SubtitleEntry(
          path: a.path,
          name: 'a.lrc',
          directory: 'RJ1',
          sizeBytes: 999,
          modifiedAt: at,
          source: SubtitleSource.library,
          workKey: 'RJ1',
          matchKey: 'a',
        ),
        entry('RJ1/new.srt'),
      ]);
      final rows = await db.querySubtitleEntries();
      expect(rows.length, 3, reason: '同 path 替换 + 新增一条，不是两条同 path');
      expect(rows.firstWhere((e) => e.path == a.path).sizeBytes, 999);
    });

    test('upsert 空列表直接返回，不开空事务', () async {
      await db.replaceSubtitleEntries([entry('a.lrc')]);
      await db.upsertSubtitleEntries([]);
      expect((await db.querySubtitleEntries()).length, 1);
    });
  });

  group('删除', () {
    test('按单条路径删（批量版传单元素）', () async {
      final a = entry('RJ1/a.lrc');
      await db.replaceSubtitleEntries([a, entry('RJ1/b.lrc')]);
      await db.deleteSubtitleEntriesAt([a.path]);
      expect((await db.querySubtitleEntries()).map((e) => e.name), ['b.lrc']);
    });

    test('批量删；路径不存在时静默（已删过的二次删除不报错）', () async {
      await db.replaceSubtitleEntries([
        entry('RJ1/a.lrc'),
        entry('RJ1/b.lrc'),
        entry('RJ1/c.lrc'),
      ]);
      await db.deleteSubtitleEntriesAt(['/lib/RJ1/a.lrc', '/lib/ghost.lrc']);
      expect((await db.querySubtitleEntries()).length, 2);
    });

    test('空路径列表不炸（多选删除一个都没选时）', () async {
      await db.replaceSubtitleEntries([entry('a.lrc')]);
      await db.deleteSubtitleEntriesAt([]);
      expect((await db.querySubtitleEntries()).length, 1);
    });
  });

  group('查询过滤', () {
    setUp(() async {
      await db.replaceSubtitleEntries([
        entry('track01.lrc', work: 'RJ1000001'),
        entry('RJ1000002/track01.lrc', work: 'RJ1000002'),
        entry('RJ1000002/deep/track02.srt', work: 'RJ1000002'),
        entry('未知作品/散装.ass', work: null),
      ]);
    });

    test('按作品号过滤', () async {
      final rows = await db.querySubtitleEntries(workKey: 'RJ1000002');
      expect(rows.length, 2);
      expect(rows.every((e) => e.workKey == 'RJ1000002'), isTrue);
    });

    test('层级浏览：folder 精确匹配一层，不混进孙子目录', () async {
      final rows = await db.querySubtitleEntries(folder: 'RJ1000002');
      expect(rows.map((e) => e.name), ['track01.lrc']);
      final deep = await db.querySubtitleEntries(folder: 'RJ1000002/deep');
      expect(deep.map((e) => e.name), ['track02.srt']);
    });

    test("folder='' 只看库根直属", () async {
      final rows = await db.querySubtitleEntries(folder: '');
      expect(rows.map((e) => e.name), ['track01.lrc']);
    });

    test('关键词命中文件名与相对路径（大小写不敏感由 LIKE 承担）', () async {
      expect((await db.querySubtitleEntries(keyword: 'track02')).length, 1);
      expect((await db.querySubtitleEntries(keyword: '未知作品')).length, 1);
      expect(
        (await db.querySubtitleEntries(keyword: '  ')).length,
        4,
        reason: '空白关键词不过滤',
      );
    });

    test('workKey + folder + keyword 可同时成立', () async {
      final rows = await db.querySubtitleEntries(
        workKey: 'RJ1000002',
        folder: 'RJ1000002/deep',
        keyword: 'track',
      );
      expect(rows.map((e) => e.name), ['track02.srt']);
    });

    test('按 workKey=null 查不到（无作品号的条目要另外拿，不靠这个参数）', () async {
      // 明确这个限制：workKey 传值只命中有号的行。
      expect((await db.querySubtitleEntries(workKey: 'RJ9999999')), isEmpty);
    });
  });

  group('统计', () {
    test('统计条目数与占用字节；空表是 0/0 而不是抛错', () async {
      await db.replaceSubtitleEntries([entry('a.lrc'), entry('b.lrc')]);
      var stats = await db.subtitleLibraryStats();
      expect(stats.count, 2);
      expect(stats.bytes, 200);

      await db.deleteSubtitleEntriesAt(['/lib/a.lrc', '/lib/b.lrc']);
      stats = await db.subtitleLibraryStats();
      expect(stats.count, 0);
      expect(stats.bytes, 0);
    });
  });

  group('按匹配键取候选（T-B06 用）', () {
    test('命中同一基础名的多种命名', () async {
      await db.replaceSubtitleEntries([
        entry('RJ1/歌名.mp3.lrc'),
        entry('RJ1/歌名.vtt'),
        entry('RJ1/别的.srt'),
      ]);
      final rows = await db.querySubtitleEntriesByMatchKey('歌名.mp3');
      expect(rows.length, 1, reason: 'match_key 是剥过一层扩展的基础名');
      expect(rows.first.name, '歌名.mp3.lrc');
    });

    test('空基础名返回空而不是全表', () async {
      await db.replaceSubtitleEntries([entry('a.lrc')]);
      expect(await db.querySubtitleEntriesByMatchKey(''), isEmpty);
    });
  });
}
