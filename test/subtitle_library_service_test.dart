import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/subtitle_library_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 字幕库服务层（T-H10）：中央库落盘、两源合并、优先级、改名/移动/删除。
///
/// 库根用 SharedPreferences 覆盖项指向临时目录，测试不碰真机公共存储。
/// 作品号一律写成 RJ + 7 位（`scan_rules.rjPattern` 只认 6~8 位，
/// 三位号不会被识别成作品，测试会退化成"全部落库根"而测不到分目录）。
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('rl_sublib');
    SharedPreferences.setMockInitialValues({
      subtitleLibraryRootOverrideKey: root.path,
    });
  });
  tearDown(() async => root.delete(recursive: true));

  Future<File> seed(String rel, String content) async {
    final file = File(p.join(root.path, rel));
    await file.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  group('库根解析', () {
    test('覆盖项可读 → 生效', () async {
      expect(await SubtitleLibraryDirectory.resolve(), root.path);
    });

    test('覆盖项不可用时明确报错，不静默切空目录', () async {
      SharedPreferences.setMockInitialValues({
        subtitleLibraryRootOverrideKey: p.join(root.path, 'not_mounted_card'),
      });
      await expectLater(
        SubtitleLibraryDirectory.resolve(),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('saveOverride(null) 清除覆盖项', () async {
      await SubtitleLibraryDirectory.saveOverride(null);
      expect(await SubtitleLibraryDirectory.savedOverride(), isNull);
    });
  });

  group('条目索引', () {
    test('只收字幕扩展名，隐藏文件与图片不进列表', () async {
      await seed('RJ1000001/a.lrc', '[00:00.00]x');
      await seed('RJ1000001/b.srt', 'x');
      await seed('RJ1000001/cover.jpg', 'x');
      await seed('RJ1000001/.hidden.lrc', 'x');
      final entries = await listLibraryEntries();
      expect(entries.map((e) => e.name).toList(), ['a.lrc', 'b.srt']);
      expect(entries.first.relativePath, 'RJ1000001/a.lrc');
      expect(entries.first.directory, 'RJ1000001');
    });

    test('路径里没有 RJ 号时归到库根，workKey 为 null', () async {
      await seed('loose.lrc', '[00:00.00]x');
      final entries = await listLibraryEntries();
      expect(entries.single.workKey, isNull);
      expect(entries.single.directory, '');
    });

    test('目录名带 BJ/VJ 号也能识别作品键', () async {
      await seed('BJ7777777/x.lrc', '[00:00.00]x');
      expect((await listLibraryEntries()).single.workKey, 'BJ7777777');
    });

    test('库目录缺失时保留索引并报告不可用', () async {
      final empty = p.join(root.path, 'sub');
      SharedPreferences.setMockInitialValues({
        subtitleLibraryRootOverrideKey: empty,
      });
      await expectLater(
        listLibraryEntries(),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('ass/sbv/ttml 入库（T-B05 补齐的格式真的能用）', () async {
      await seed('RJ1000002/a.ass', '[Script Info]');
      await seed('RJ1000002/b.sbv', '0:00:01.000,0:00:02.000');
      await seed('RJ1000002/c.ttml', '<tt>');
      expect((await listLibraryEntries()).length, 3);
    });
  });

  group('导入', () {
    test('单文件导入按作品号建子目录，不覆盖同名（加序号）', () async {
      final src = await seed('in/RJ1000011/track01.lrc', '[00:01.00]第一句');
      final first = await adoptIntoLibrary(src.path);
      expect(first.relativePath, 'RJ1000011/track01.lrc');
      final second = await adoptIntoLibrary(src.path);
      expect(second.name, 'track01 (2).lrc', reason: '绝不静默覆盖用户已有字幕');
      expect(File(first.path).readAsStringSync(), '[00:01.00]第一句');
    });

    test('导入是复制：源文件留在原地（用户没要求搬走）', () async {
      final src = await seed('in/RJ1000012/track.lrc', '[00:00.00]x');
      await adoptIntoLibrary(src.path);
      expect(await src.exists(), isTrue);
    });

    test('非字幕文件拒收并说明原因', () async {
      final src = await seed('in/note.txt', 'hello');
      expect(
        () => adoptIntoLibrary(src.path),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('整文件夹导入保留子目录层级', () async {
      await seed('in/RJ1000013/AudioWorks/a.lrc', '[00:00.00]a');
      await seed('in/RJ1000013/AudioWorks/deep/b.srt', 'b');
      await seed('in/RJ1000013/cover.jpg', 'x');
      final result = await importFolder(p.join(root.path, 'in', 'RJ1000013'));
      expect(result.count, 2);
      expect(result.imported.map((e) => e.relativePath).toSet(), {
        'RJ1000013/AudioWorks/a.lrc',
        'RJ1000013/AudioWorks/deep/b.srt',
      });
    });

    test('粘贴文本：裸名自动补 .lrc，空内容拒收', () async {
      final result = await importText(
        content: '[00:00.00]手工歌词',
        name: 'RJ1000014 手打',
      );
      expect(result.imported.single.name, 'RJ1000014 手打.lrc');
      expect(result.imported.single.workKey, 'RJ1000014');
      await expectLater(
        importText(content: '   ', name: 'x'),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('结果汇总如实交代导入条数', () async {
      final dir = p.join(root.path, 'in', 'mixed');
      await seed('in/mixed/a.lrc', '[00:00.00]a');
      await seed('in/mixed/pic.png', 'x');
      final result = await importFolder(dir);
      expect(result.count, 1);
      expect(result.summary, contains('已导入 1 条'));
    });
  });

  group('两源合并与优先级', () {
    test('同一路径只留一条', () {
      final entry = _lib('${root.path}/RJ1000021/a.lrc', 'a.lrc');
      expect(mergeEntries([entry], [entry]).length, 1);
    });

    // 同基础名的两条必须**都留着**：调轴（T-B01）另存的文件天然与原字幕
    // 同基础名，一旦去重就会悄悄丢掉一份，用户保存完字幕毫无变化也不报错。
    // 优先级靠列表顺序表达（matchLibraryEntryFor 取第一个命中项）。
    test('同作品同基础名的两条都保留，默认中央库排在前面', () {
      final lib = _lib('${root.path}/RJ1000022/a.lrc', 'a.lrc');
      final side = _side('/music/RJ1000022/a.lrc', 'a.lrc');
      final merged = mergeEntries([lib], [side]);
      expect(merged.length, 2);
      expect(merged.first.source, SubtitleSource.library);
      // 真正要守的验收点：播放时取到的就是优先那一份。
      expect(matchLibraryEntryFor('a.mp3', merged)?.path, lib.path);
    });

    test('libraryFirst=false 时同目录那份排前面（T-B08 开关的另一向）', () {
      final lib = _lib('${root.path}/RJ1000023/a.lrc', 'a.lrc');
      final side = _side('/music/RJ1000023/a.lrc', 'a.lrc');
      final merged = mergeEntries([lib], [side], libraryFirst: false);
      expect(merged.length, 2);
      expect(merged.first.source, SubtitleSource.sidecar);
      expect(matchLibraryEntryFor('a.mp3', merged)?.path, side.path);
    });

    test('不同作品的同名条目都保留（去重键含作品号）', () {
      final a = _lib('${root.path}/RJ1000024/a.lrc', 'a.lrc');
      final b = _lib('${root.path}/RJ1000025/a.lrc', 'a.lrc');
      expect(mergeEntries([a], [b]).length, 2);
    });

    test('sidecar 条目取自音轨的 lyricPath/subtitlePath 且去重', () async {
      // 必须真实存在：sidecarEntries 会 stat 校验，"扫到但文件已被移走"的
      // 记录不该进列表（进了就是点下去打不开的死条目）。
      final lrc = await seed('music/RJ1000061/a.lrc', 'a');
      final vtt = await seed('music/RJ1000061/a.vtt', 'a');
      final nodes = [
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: false,
          name: 'a.mp3',
          relativePath: 'a.mp3',
          parentPath: '',
          filePath: '/music/a.mp3',
          lyricPath: lrc.path,
          subtitlePath: vtt.path,
        ),
        // 同一作品另一条音轨指向同一个字幕文件。
        FileNode(
          id: 2,
          workId: 1,
          isDirectory: false,
          name: 'b.mp3',
          relativePath: 'b.mp3',
          parentPath: '',
          filePath: '/music/b.mp3',
          lyricPath: lrc.path,
        ),
        const FileNode(
          id: 3,
          workId: 1,
          isDirectory: true,
          name: 'sub',
          relativePath: 'sub',
          parentPath: '',
        ),
      ];
      final entries = sidecarEntries(nodes);
      expect(entries.length, 2);
      expect(entries.every((e) => e.source == SubtitleSource.sidecar), isTrue);
    });

    test('指向已消失文件的 sidecar 条目被丢掉', () {
      final entries = sidecarEntries([
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: false,
          name: 'a.mp3',
          relativePath: 'a.mp3',
          parentPath: '',
          filePath: '/music/a.mp3',
          lyricPath: p.join(root.path, 'already-gone.lrc'),
        ),
      ]);
      expect(entries, isEmpty);
    });
  });

  group('改名 / 移动 / 删除', () {
    test('改名保留原扩展名', () async {
      final src = await seed('in/RJ1000031/x.lrc', '[00:00.00]x');
      final entry = await adoptIntoLibrary(src.path);
      final renamed = await renameEntry(entry, '第一回');
      expect(renamed.name, '第一回.lrc');
      expect(File(renamed.path).existsSync(), isTrue);
      expect(File(entry.path).existsSync(), isFalse, reason: 'rename 不留原件');
    });

    test('改名撞已有名 → 加序号而不是覆盖', () async {
      final a = await adoptIntoLibrary(
        (await seed('in/RJ1000032/a.lrc', 'a')).path,
      );
      final b = await adoptIntoLibrary(
        (await seed('in/RJ1000032/b.lrc', 'b')).path,
      );
      final renamed = await renameEntry(b, 'a');
      expect(renamed.name, 'a (2).lrc');
      expect(File(a.path).readAsStringSync(), 'a', reason: 'a.lrc 内容没被动');
    });

    test('同目录字幕不许改名/移动（会破坏它与音轨的同目录关系）', () {
      final side = _side('/music/RJ1000033/a.lrc', 'a.lrc');
      expect(
        () => renameEntry(side, 'x'),
        throwsA(isA<SubtitleLibraryException>()),
      );
      expect(
        () => moveEntry(side, 'RJ1000099'),
        throwsA(isA<SubtitleLibraryException>()),
      );
    });

    test('移动到库内子目录，路径与展示目录同步更新', () async {
      final entry = await adoptIntoLibrary(
        (await seed('in/RJ1000034/a.lrc', 'a')).path,
      );
      final moved = await moveEntry(entry, '已解析');
      expect(moved.relativePath, '已解析/a.lrc');
      expect(moved.directory, '已解析');
      expect(File(moved.path).existsSync(), isTrue);
    });

    test('移动路径里的 .. 被清洗，越不出库根', () async {
      final entry = await adoptIntoLibrary(
        (await seed('in/RJ1000035/a.lrc', 'a')).path,
      );
      final moved = await moveEntry(entry, '../../escape');
      expect(moved.relativePath, 'a.lrc', reason: '越界段被丢掉 = 移到库根');
      expect(p.isWithin(root.path, moved.path), isTrue);
    });

    test('删除：中央库真删文件，sidecar 不碰用户文件', () async {
      final entry = await adoptIntoLibrary(
        (await seed('in/RJ1000036/a.lrc', 'a')).path,
      );
      expect(await deleteEntry(entry), isTrue);
      expect(File(entry.path).existsSync(), isFalse);

      final music = await seed('keepme.lrc', 'keep me');
      final side = _side(music.path, 'keepme.lrc');
      expect(await deleteEntry(side), isFalse);
      expect(await music.exists(), isTrue);
    });

    test('批量删除只报真正删掉的路径', () async {
      final e1 = await adoptIntoLibrary(
        (await seed('in/RJ1000037/a.lrc', 'a')).path,
      );
      final e2 = await adoptIntoLibrary(
        (await seed('in/RJ1000037/b.lrc', 'b')).path,
      );
      await deleteEntry(e2); // 先删一次，第二次是"已不存在"
      final removed = await deleteEntries([e1, e2]);
      expect(removed, [e1.path]);
    });
  });

  group('层级与统计', () {
    test('子目录列表递归且不含隐藏目录', () async {
      await seed('RJ1000041/deep/x.lrc', 'x');
      await seed('.cache/y.lrc', 'y');
      await seed('loose.lrc', 'z');
      final folders = await listLibraryFolders();
      expect(folders, containsAll(['RJ1000041', 'RJ1000041/deep']));
      expect(folders.any((f) => f.contains('.cache')), isFalse);
    });

    test('统计条目数/字节/目录数', () async {
      await seed('RJ1000042/a.lrc', '0123456789'); // 10 字节
      await seed('RJ1000042/b.lrc', '0123');
      final stats = await libraryStats();
      expect(stats.count, 2);
      expect(stats.bytes, 14);
      expect(stats.folders, 1);
    });
  });

  group('筛选与匹配入口', () {
    test('关键词命中文件名、相对路径与作品号', () {
      final entries = [
        _lib(
          '${root.path}/RJ1000051/track01.lrc',
          'track01.lrc',
          relative: 'RJ1000051/track01.lrc',
        ),
        _lib(
          '${root.path}/RJ1000052/other.srt',
          'other.srt',
          relative: 'RJ1000052/other.srt',
        ),
      ];
      expect(filterEntries(entries, 'track').length, 1);
      expect(filterEntries(entries, 'RJ1000052').single.name, 'other.srt');
      expect(filterEntries(entries, '   ').length, 2, reason: '空白关键词不过滤');
    });

    test('给音轨找字幕：三层规则与详情页同源', () {
      final candidates = [_lib('${root.path}/x.lrc', '歌名.mp3.lrc')];
      expect(
        matchLibraryEntryFor('歌名.mp3', candidates)?.name,
        '歌名.mp3.lrc',
        reason: '第〇层：字幕名去扩展 = 音轨完整名',
      );
      expect(matchLibraryEntryFor('另一首.mp3', candidates), isNull);
      expect(matchLibraryEntryFor('', candidates), isNull);
    });

    test('跨容器同名可命中（第一层比的是基础名，不是完整名）', () {
      final candidates = [_lib('${root.path}/x.lrc', '歌名.mp3.lrc')];
      expect(
        matchLibraryEntryFor('歌名.mp4', candidates)?.name,
        '歌名.mp3.lrc',
        reason: '同一内容换容器不该判成无字幕',
      );
    });
  });
}

/// 走服务层的 [makeEntry]：workKey / matchKey 由同一套规则算出，
/// 测试里的条目与真实入库的条目才可比（手填容易造出生产上不可能出现的组合）。
SubtitleEntry _lib(String path, String name, {String relative = ''}) =>
    makeEntry(
      path: path,
      name: name,
      directory: '',
      relativePath: relative,
      sizeBytes: 1,
      modifiedAt: DateTime(2026, 10, 7),
      source: SubtitleSource.library,
    );

SubtitleEntry _side(String path, String name) => makeEntry(
  path: path,
  name: name,
  directory: p.dirname(path),
  sizeBytes: 1,
  modifiedAt: DateTime(2026, 10, 7),
  source: SubtitleSource.sidecar,
);
