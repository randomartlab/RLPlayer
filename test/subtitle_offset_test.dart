import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_library_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 字幕调轴（T-B01）：时间轴平移、丢行报告、LRC 导出、另存落盘。
void main() {
  sqfliteFfiInit();
  Lyrics sample(List<String> texts, {int stepMs = 5000}) => Lyrics(
    lines: [
      for (var i = 0; i < texts.length; i++)
        LyricLine(
          timestamp: Duration(milliseconds: stepMs * i),
          text: texts[i],
        ),
    ],
  );

  group('shiftedBy', () {
    test('往后推：每行时间戳加偏移，文本不变', () {
      final lyrics = sample(['第一句', '第二句', '第三句']);
      final shifted = lyrics.shiftedBy(const Duration(milliseconds: 1500));
      expect(shifted.lines.map((l) => l.timestamp.inMilliseconds).toList(), [
        1500,
        6500,
        11500,
      ]);
      expect(shifted.lines.map((l) => l.text).toList(), ['第一句', '第二句', '第三句']);
    });

    test('零偏移返回等值内容（不做无谓重建）', () {
      final lyrics = sample(['a', 'b']);
      final same = lyrics.shiftedBy(Duration.zero);
      expect(same.lines.length, 2);
      expect(same.lines.first.timestamp, Duration.zero);
    });

    test('往前推到负时刻的行被丢掉，不钳在 0', () {
      // 钳到 0 会让开头几行全挤在同一时刻、随播放一起闪，比少显示更难懂。
      final lyrics = sample(['a', 'b', 'c', 'd'], stepMs: 1000); // 0/1/2/3s
      final shifted = lyrics.shiftedBy(const Duration(milliseconds: -1500));
      expect(shifted.lines.map((l) => l.text).toList(), ['c', 'd']);
      expect(shifted.lines.first.timestamp, const Duration(milliseconds: 500));
    });

    test('全部推掉时返回空歌词而不是报错', () {
      final lyrics = sample(['a'], stepMs: 1000);
      final shifted = lyrics.shiftedBy(const Duration(seconds: -5));
      expect(shifted.isEmpty, isTrue);
      expect(shifted.lines, isEmpty);
    });

    test('定位仍走二分：偏移后的字幕在 t 时刻取到对的行', () {
      final lyrics = sample([
        'a',
        'b',
        'c',
      ]).shiftedBy(const Duration(milliseconds: 2000));
      // 时间轴现在是 2s/7s/12s。
      expect(
        lyrics.lineIndexAt(const Duration(seconds: 1)),
        0,
        reason: '早于首行按既有约定返回 0',
      );
      expect(lyrics.lineIndexAt(const Duration(seconds: 8)), 1);
      expect(lyrics.lineIndexAt(const Duration(seconds: 30)), 2);
    });
  });

  group('droppedByShift 方向', () {
    test('往前推（负偏移）才报丢行数', () {
      final lyrics = sample(['a', 'b', 'c', 'd'], stepMs: 1000);
      expect(lyrics.droppedByShift(const Duration(milliseconds: -1500)), 2);
      expect(lyrics.droppedByShift(const Duration(seconds: -5)), 4);
    });

    test('往后推与零偏移都不丢行', () {
      final lyrics = sample(['a', 'b'], stepMs: 1000);
      expect(lyrics.droppedByShift(const Duration(seconds: 3)), 0);
      expect(lyrics.droppedByShift(Duration.zero), 0);
    });

    test('报的数与实际丢的行数一致（UI 那行提示靠它）', () {
      final lyrics = sample(['a', 'b', 'c'], stepMs: 1000);
      const offset = Duration(milliseconds: -1500);
      expect(
        lyrics.lines.length - lyrics.shiftedBy(offset).lines.length,
        lyrics.droppedByShift(offset),
      );
    });
  });

  group('toLrc 导出', () {
    test('时间戳写 [mm:ss.xx] 百分秒', () {
      final lrc = sample(['第一句', '第二句'], stepMs: 1500).toLrc();
      expect(lrc, contains('[00:00.00]第一句'));
      expect(lrc, contains('[00:01.50]第二句'));
    });

    // LRC 的百分秒只有 10ms 粒度，所以精确往返只对 10ms 对齐的值成立。
    // 原先这条断言拿 1234ms 要求读回完全相等，那是我把换算写在了 reason
    // 里却仍断言精确 —— 失败的是测试，不是实现。
    test('导出结果能被 Lyrics.parse 精确读回（10ms 对齐的时间戳）', () {
      final shifted = sample([
        'a',
        'b',
        'c',
      ]).shiftedBy(const Duration(milliseconds: 1230));
      final parsed = Lyrics.parse(shifted.toLrc());
      expect(parsed, isNotNull);
      expect(
        parsed!.lines.map((l) => l.timestamp.inMilliseconds).toList(),
        shifted.lines.map((l) => l.timestamp.inMilliseconds).toList(),
      );
      expect(parsed.lines.map((l) => l.text).toList(), ['a', 'b', 'c']);
    });

    test('非 10ms 对齐时向下取整，精度损失 <10ms 且不丢行', () {
      final shifted = sample([
        'a',
        'b',
        'c',
      ]).shiftedBy(const Duration(milliseconds: 1234));
      final parsed = Lyrics.parse(shifted.toLrc())!;
      expect(parsed.lines.length, 3, reason: '精度损失不能变成丢行');
      expect(parsed.lines.first.timestamp, const Duration(milliseconds: 1230));
      for (var i = 0; i < parsed.lines.length; i++) {
        final loss =
            (parsed.lines[i].timestamp.inMilliseconds -
                    shifted.lines[i].timestamp.inMilliseconds)
                .abs();
        expect(loss, lessThan(10));
      }
    });

    test('超过 1 分钟的时长写进分位（不溢出成非法时间戳）', () {
      final long = Lyrics(
        lines: [
          const LyricLine(
            timestamp: Duration(minutes: 65, seconds: 7, milliseconds: 400),
            text: '长册后段',
          ),
        ],
      );
      final lrc = long.toLrc();
      expect(lrc, contains('[65:07.40]长册后段'));
      expect(
        Lyrics.parse(lrc)!.lines.first.timestamp,
        const Duration(minutes: 65, seconds: 7, milliseconds: 400),
      );
    });

    test('带标题/艺术家头信息', () {
      final lrc = sample(['a']).toLrc(title: '作品名', artist: '声优');
      expect(lrc, startsWith('[ti:作品名]\n[ar:声优]\n'));
    });

    test('空歌词返回空串，不产出一份"看着像成功"的空文件', () {
      expect(Lyrics(lines: const []).toLrc(title: '有头也没用'), isEmpty);
    });

    test('导出按时间升序写（不依赖调用时的行序）', () {
      final shuffled = Lyrics(
        lines: const [
          LyricLine(timestamp: Duration(seconds: 9), text: '后'),
          LyricLine(timestamp: Duration(seconds: 1), text: '前'),
        ],
      );
      final lrc = shuffled.toLrc();
      expect(lrc.indexOf('前') < lrc.indexOf('后'), isTrue);
    });
  });

  group('saveAdjustedLyrics 落盘', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('rl_offset_save');
      SharedPreferences.setMockInitialValues({
        subtitleLibraryRootOverrideKey: root.path,
      });
    });
    tearDown(() async => root.delete(recursive: true));

    test('落盘文件名与源字幕同基础名（这是能不能匹配上音轨的关键）', () async {
      final entry = await saveAdjustedLyrics(
        lrcContent: '[00:02.00]调过的',
        sourcePath: '/music/RJ1000077/歌名.mp3.lrc',
      );
      expect(entry.name, '歌名.lrc', reason: '加任何后缀都会让 match_key 判不上音轨');
      expect(entry.workKey, 'RJ1000077');
      expect(File(entry.path).readAsStringSync(), '[00:02.00]调过的');
    });

    test('源在别的目录（sidecar）也只写进字幕库，不动用户目录', () async {
      final userFile = File(p.join(root.path, 'audio', '歌名.mp3.lrc'));
      await userFile.create(recursive: true);
      await userFile.writeAsString('[00:00.00]原始');
      final saved = await saveAdjustedLyrics(
        lrcContent: '[00:01.00]调过的',
        sourcePath: userFile.path,
      );
      expect(
        p.equals(p.dirname(saved.path), p.join(root.path, 'audio')),
        isFalse,
        reason: '落点必须在库根，不是用户音频目录',
      );
      expect(
        userFile.readAsStringSync(),
        '[00:00.00]原始',
        reason: '用户目录里那份一个字节都没动',
      );
    });

    test('重复保存覆盖同一份文件（同一字幕的新版本，不产副本）', () async {
      await saveAdjustedLyrics(
        lrcContent: '[00:01.00]第一版',
        sourcePath: '/x/RJ1000078/歌名.lrc',
      );
      final second = await saveAdjustedLyrics(
        lrcContent: '[00:03.00]第二版',
        sourcePath: '/x/RJ1000078/歌名.lrc',
      );
      expect(second.name, '歌名.lrc');
      expect(File(second.path).readAsStringSync(), '[00:03.00]第二版');
      expect(
        Directory(p.dirname(second.path)).listSync().whereType<File>().length,
        1,
      );
    });

    test('无作品号时落库根', () async {
      final entry = await saveAdjustedLyrics(
        lrcContent: '[00:00.00]散装',
        sourcePath: '/somewhere/track01.srt',
      );
      expect(entry.directory, '');
      expect(entry.name, 'track01.lrc');
    });

    test('在线字幕没有文件名 → 用调用方给的音轨名落盘', () async {
      final entry = await saveAdjustedLyrics(
        lrcContent: '[00:00.00]x',
        sourcePath: 'https://api.asmr.one/api/file/abc123.mp3.vtt',
        sourceName: '午夜电台',
      );
      expect(entry.name, '午夜电台.lrc');
    });

    test('源名剥完扩展什么都不剩时兜底命名，不产出隐藏文件', () async {
      // 文件名就是 `.lrc` 这种：basename 为空 → 落盘成 `.lrc` 会被当隐藏文件
      // 跳过，用户保存完在列表里根本找不到。
      final entry = await saveAdjustedLyrics(
        lrcContent: '[00:00.00]x',
        sourcePath: '/x/.lrc',
      );
      expect(entry.name, '字幕.lrc');
      expect(entry.name.startsWith('.'), isFalse);
    });

    test('空内容拒收（不写一个 0 字节文件占位）', () async {
      expect(
        () => saveAdjustedLyrics(
          lrcContent: '   ',
          sourcePath: '/x/RJ1000079/a.lrc',
        ),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('给了 db 就进索引表，按作品号可查', () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      final db = LocalLibraryDatabase.fromDatabase(raw);
      await saveAdjustedLyrics(
        lrcContent: '[00:01.00]调过的',
        sourcePath: '/x/RJ1000080/歌名.mp3.lrc',
        db: db,
      );
      final rows = await db.querySubtitleEntries(workKey: 'RJ1000080');
      expect(rows.map((e) => e.name), ['歌名.lrc']);
      expect(rows.single.matchKey, '歌名');
      await raw.close();
    });
  });
}
