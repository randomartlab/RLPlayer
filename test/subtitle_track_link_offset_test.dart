import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  group('音轨级手动关联与调轴持久化', () {
    late Directory dir;
    late Database raw;
    late LocalLibraryDatabase db;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('rl-track-link-');
      raw = await databaseFactoryFfi.openDatabase('${dir.path}/lib.db');
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      db = LocalLibraryDatabase.fromDatabase(raw);
      await db.subtitles.ensure();
    });

    tearDown(() async {
      await raw.close();
      await dir.delete(recursive: true);
    });

    test('关联写入 / 覆盖 / 清除，无作品号作品也能保存', () async {
      await db.subtitles.saveTrackLink(
        trackKey: 'node_7',
        workKey: null,
        audioName: '无RJ作品/01.wav',
        relativePath: '01.wav',
        subtitlePath: '/lib/无RJ作品/01.lrc',
      );
      expect(await db.subtitles.trackLink('node_7'), '/lib/无RJ作品/01.lrc');

      await db.subtitles.saveTrackLink(
        trackKey: 'node_7',
        workKey: null,
        audioName: '无RJ作品/01.wav',
        relativePath: '01.wav',
        subtitlePath: '/lib/无RJ作品/01.其他.lrc',
      );
      expect(await db.subtitles.trackLink('node_7'), '/lib/无RJ作品/01.其他.lrc');

      await db.subtitles.clearTrackLink('node_7');
      expect(await db.subtitles.trackLink('node_7'), isNull);
      expect(await db.subtitles.trackLink('node_999'), isNull);
    });

    test('表随 store 初始化幂等建立，重复 ensure 不报错', () async {
      await db.subtitles.ensure();
      await db.subtitles.saveTrackLink(
        trackKey: 'node_1',
        subtitlePath: '/a.lrc',
      );
      expect(await db.subtitles.trackLink('node_1'), '/a.lrc');
    });

    test('调轴按「音轨 + 字幕」分别保存，换字幕、换音轨互不影响', () async {
      expect(await db.subtitles.offsetFor('node_1', '/s/a.lrc'), 0);
      await db.subtitles.saveOffset('node_1', '/s/a.lrc', 250);
      await db.subtitles.saveOffset('node_1', '/s/b.lrc', -300);
      await db.subtitles.saveOffset('node_2', '/s/a.lrc', 500);

      expect(await db.subtitles.offsetFor('node_1', '/s/a.lrc'), 250);
      expect(await db.subtitles.offsetFor('node_1', '/s/b.lrc'), -300);
      expect(await db.subtitles.offsetFor('node_2', '/s/a.lrc'), 500);
      expect(await db.subtitles.offsetFor('node_1', '/s/c.lrc'), 0);

      // 保存 0 = 清除该项，回到默认 0。
      await db.subtitles.saveOffset('node_1', '/s/a.lrc', 0);
      expect(await db.subtitles.offsetFor('node_1', '/s/a.lrc'), 0);
      final rows = await raw.query(
        'subtitle_offsets',
        where: 'track_key = ? AND subtitle_key = ?',
        whereArgs: ['node_1', '/s/a.lrc'],
      );
      expect(rows, isEmpty);
    });
  });

  group('L4 编号整体偏移候选建议', () {
    test('0章~6章 ↔ 1.~7.：给出 7 条一一对应，但自动匹配仍不命中', () {
      const audio = [
        'RJ01774150/0章_バイブ.wav',
        'RJ01774150/1章_夫を.wav',
        'RJ01774150/2章_社長.wav',
        'RJ01774150/3章_悶絶.wav',
        'RJ01774150/4章_我慢.wav',
        'RJ01774150/5章_ぎちぎち.wav',
        'RJ01774150/6章_報告.wav',
      ];
      const caps = [
        'RJ01774150/1.第一段.lrc',
        'RJ01774150/2.第二段.lrc',
        'RJ01774150/3.第三段.lrc',
        'RJ01774150/4.第四段.lrc',
        'RJ01774150/5.第五段.lrc',
        'RJ01774150/6.第六段.lrc',
        'RJ01774150/7.第七段.lrc',
      ];
      final map = subtitleNumberShiftSuggestions<String>(
        audio,
        caps,
        pathOf: (s) => s,
      );
      expect(map.length, 7);
      for (var i = 0; i < 7; i++) {
        expect(map[audio[i]], caps[i]);
      }
      // 自动匹配不因“能对上编号”而放行：仍是 0 命中。
      for (final a in audio) {
        expect(
          subtitlePathCandidates(
            a,
            caps,
            pathOf: (s) => s,
            audioPaths: audio,
            allowNumberedAlignment: true,
          ),
          isEmpty,
          reason: a,
        );
      }
      // 同名音轨的条目名与字幕名不同才走到这里；汉字名字不同不影响编号解析。
    });

    test('编号偏移不固定、数量不等、编号重复、编号相同都不给建议', () {
      Map<String, String> suggest(List<String> audio, List<String> caps) =>
          subtitleNumberShiftSuggestions<String>(
            audio,
            caps,
            pathOf: (s) => s,
          );

      // 数量不等。
      expect(
        suggest(['RJ1/0章_a.wav', 'RJ1/1章_b.wav'], ['RJ1/1.x.lrc']),
        isEmpty,
      );
      // 偏移不固定（0↔1、1↔3）。
      expect(
        suggest(
          ['RJ1/0章_a.wav', 'RJ1/1章_b.wav'],
          ['RJ1/1.x.lrc', 'RJ1/3.y.lrc'],
        ),
        isEmpty,
      );
      // 编号相同：不归 L4 管（会走正常同编号匹配）。
      expect(
        suggest(
          ['RJ1/01_a.wav', 'RJ1/02_b.wav'],
          ['RJ1/1.x.lrc', 'RJ1/2.y.lrc'],
        ),
        isEmpty,
      );
      // 重复编号。
      expect(
        suggest(
          ['RJ1/1章_a.wav', 'RJ1/1章_b.wav'],
          ['RJ1/1.x.lrc', 'RJ1/2.y.lrc'],
        ),
        isEmpty,
      );
      // 只有音效轨不参与，数量自然不等 → 不给建议。
      expect(
        suggest(
          ['RJ1/SFX_only/0章_a.wav', 'RJ1/1章_b.wav'],
          ['RJ1/1.x.lrc', 'RJ1/2.y.lrc'],
        ),
        isEmpty,
      );
      // 单个音轨不足以证明对应。
      expect(
        suggest(['RJ1/0章_a.wav'], ['RJ1/1.x.lrc']),
        isEmpty,
      );
    });
  });
}
