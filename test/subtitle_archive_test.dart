import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/subtitle_archive.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:path/path.dart' as p;

/// 字幕库压缩包导入的安全层（T-H10）：路径穿越、大小上限、归属目录判定。
///
/// 这一层是唯一"由外部输入决定写到哪里、写多少"的代码，测试全部围绕
/// 它坏掉时的表现：会不会写到库外、会不会把磁盘写满、少了几条时告不告知。
void main() {
  group('sanitizeArchivePath', () {
    test('正常相对路径原样通过（Windows 反斜杠归一为正斜杠）', () {
      expect(
        sanitizeArchivePath('RJ1234567/track01.lrc'),
        'RJ1234567/track01.lrc',
      );
      expect(
        sanitizeArchivePath(r'RJ1234567\sub\track01.lrc'),
        'RJ1234567/sub/track01.lrc',
      );
    });

    test('空段与 . 段被归一，不算攻击', () {
      expect(sanitizeArchivePath('a//b.txt'), 'a/b.txt');
      expect(sanitizeArchivePath('./a/./b.txt'), 'a/b.txt');
      expect(sanitizeArchivePath('a/b/'), 'a/b');
    });

    test('越出根的上跳一律拒绝', () {
      expect(sanitizeArchivePath('../evil.txt'), isNull);
      expect(sanitizeArchivePath('a/../../evil.txt'), isNull);
      expect(sanitizeArchivePath(r'..\..\evil.txt'), isNull);
    });

    test('同级回退不越界，清洗后仍在根内', () {
      expect(sanitizeArchivePath('a/b/../c.txt'), 'a/c.txt');
    });

    test('绝对路径与盘符拒绝', () {
      expect(sanitizeArchivePath('/etc/passwd'), isNull);
      expect(sanitizeArchivePath(r'C:\Windows\x.txt'), isNull);
      expect(sanitizeArchivePath('C:/x.txt'), isNull);
      expect(sanitizeArchivePath(r'\\server\share\x.txt'), isNull);
    });

    test('NUL 与控制字符拒绝（截尾攻击 safe.txt\\0../../evil）', () {
      expect(sanitizeArchivePath('safe.txt\x00../../evil.lrc'), isNull);
      expect(sanitizeArchivePath('bad\nname.lrc'), isNull);
    });

    test('尾随点或空格拒绝（某些文件系统会吞掉，造成同名覆盖）', () {
      expect(sanitizeArchivePath('a/evil./lrc'), isNull);
      expect(sanitizeArchivePath('evil.lrc '), isNull);
      expect(sanitizeArchivePath('a/evil. '), isNull);
      expect(sanitizeArchivePath('..'), isNull);
      expect(sanitizeArchivePath('.'), isNull);
      expect(sanitizeArchivePath(''), isNull);
    });

    test('文件名中间带空格与点完全合法，不能误拒', () {
      expect(
        sanitizeArchivePath('RJ001/track 01 ver.2.lrc'),
        'RJ001/track 01 ver.2.lrc',
      );
    });

    test('超长路径拒绝（>240）', () {
      expect(sanitizeArchivePath('${'a' * 241}/ok.lrc'), isNull);
      expect(sanitizeArchivePath('${'a' * 100}/${'b' * 100}.lrc'), isNotNull);
    });
  });

  group('根层判定', () {
    test('根层唯一项与包名同名 → 不再套一层文件夹', () {
      expect(shouldCreateFolderForArchive({'RJ1234567'}, 'RJ1234567'), isFalse);
    });

    test('散着多个根项 → 必须为这个包建归属目录', () {
      expect(shouldCreateFolderForArchive({'a.txt', 'b.txt'}, 'pack'), isTrue);
      expect(shouldCreateFolderForArchive({'other'}, 'RJ1234567'), isTrue);
    });

    test('archiveRootItems 取每条路径第一段（含反斜杠包）', () {
      final archive = buildArchive({
        'RJ001/a.lrc': 'x',
        r'RJ002\b.lrc': 'x',
        'loose.txt': 'x',
      });
      expect(archiveRootItems(archive), {'RJ001', 'RJ002', 'loose.txt'});
    });
  });

  group('planArchive', () {
    test('只保留字幕扩展名，其余计入 skippedExtension 并给出原因', () {
      final archive = buildArchive({
        'RJ001/a.lrc': '[00:00.00]ok',
        'RJ001/b.srt': 'ok',
        'RJ001/cover.jpg': 'binary',
        'RJ001/readme.txt': 'ok',
      });
      final stats = ArchivePlanStats();
      final plan = planArchive(
        archive: archive,
        sourceArchive: 'pack.zip',
        stats: stats,
      );
      // .txt 不可导：详情页与扫描引擎都不认它，收进来只会变成
      // "入库了但永远匹配不上音轨"的死条目。
      expect(plan.entries.map((e) => e.relativePath).toList(), [
        'RJ001/a.lrc',
        'RJ001/b.srt',
      ]);
      expect(stats.kept, 2);
      expect(stats.skippedExtension, 2);
      expect(stats.firstRejectedPath, contains('cover.jpg'));
      expect(stats.firstRejectReason, '非字幕文件');
    });

    test('可导入白名单与匹配层扩展名同源（三处不分叉）', () {
      expect(
        kImportableSubtitleExtensions.toSet(),
        matchSubtitleExtensions.toSet(),
      );
    });

    test('穿越条目被拒但不中断整包，其余照常可导', () {
      final archive = buildArchive({
        '../../evil.lrc': 'evil',
        'RJ001/good.lrc': '[00:00.00]ok',
        '/tmp/abs.lrc': 'abs',
      });
      final stats = ArchivePlanStats();
      final plan = planArchive(
        archive: archive,
        sourceArchive: 'pack.zip',
        stats: stats,
      );
      expect(plan.entries.length, 1);
      expect(plan.entries.single.relativePath, 'RJ001/good.lrc');
      expect(stats.skippedUnsafe, 2);
    });

    test('空文件计入 skippedEmpty', () {
      final archive = buildArchive({'RJ001/empty.lrc': ''});
      final stats = ArchivePlanStats();
      final plan = planArchive(
        archive: archive,
        sourceArchive: 'pack.zip',
        stats: stats,
      );
      expect(plan.entries, isEmpty);
      expect(stats.skippedEmpty, 1);
    });

    test('声明体积超单条上限 → 拒绝（zip 头部可伪造 size）', () {
      final archive = Archive();
      archive.add(ArchiveFile('big.lrc', kMaxEntryBytes + 1, const [1, 2, 3]));
      final stats = ArchivePlanStats();
      final plan = planArchive(
        archive: archive,
        sourceArchive: 'pack.zip',
        stats: stats,
      );
      expect(plan.entries, isEmpty);
      expect(stats.skippedTooBig, 1);
    });

    test('声明体积合计超整包上限 → 整包取消（不落一个字节）', () {
      final archive = Archive();
      for (var i = 0; i < 12; i++) {
        archive.add(ArchiveFile('f$i.lrc', 7 * 1024 * 1024, const [1]));
      }
      expect(
        () => planArchive(archive: archive, sourceArchive: 'pack.zip'),
        throwsA(
          isA<SubtitleArchiveException>().having(
            (e) => e.message,
            'message',
            contains('总大小'),
          ),
        ),
        reason: '64MB / 7MB ≈ 9 条即触发，12 条必然超',
      );
    });

    test('条目数超上限 → 整包取消', () {
      final archive = Archive();
      for (var i = 0; i < kMaxArchiveEntries + 1; i++) {
        archive.add(ArchiveFile('f$i.lrc', 1, const [1]));
      }
      expect(
        () => planArchive(archive: archive, sourceArchive: 'pack.zip'),
        throwsA(
          isA<SubtitleArchiveException>().having(
            (e) => e.message,
            'message',
            contains('条目过多'),
          ),
        ),
      );
    });
  });

  group('decodeArchiveBytes', () {
    test('合法 zip 可解', () {
      final bytes = ZipEncoder().encodeBytes(buildArchive({'a.lrc': 'x'}));
      expect(decodeArchiveBytes(bytes).files.length, 1);
    });

    test('垃圾字节收敛成可读消息，不抛底层异常', () {
      expect(
        () => decodeArchiveBytes(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8])),
        throwsA(isA<SubtitleArchiveException>()),
      );
    });
  });

  group('writeArchivePlan（真实写盘）', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('rl_sub_archive');
    });
    tearDown(() async => root.delete(recursive: true));

    test('按 folderPrefix 写到根内并保持子目录结构', () async {
      final archive = buildArchive({
        'RJ001/track01.lrc': '[00:01.00]第一句',
        'RJ001/nested/track02.srt': 'ok',
      });
      final plan = planArchive(archive: archive, sourceArchive: 'pack.zip');
      final written = await writeArchivePlan(
        plan: plan,
        destRoot: root,
        folderPrefix: 'pack',
      );
      expect(written.length, 2);
      expect(
        File(
          p.join(root.path, 'pack', 'RJ001', 'track01.lrc'),
        ).readAsStringSync(),
        '[00:01.00]第一句',
        reason: '中文按 UTF-8 往返，不能退化成 codeUnits',
      );
      expect(
        File(
          p.join(root.path, 'pack', 'RJ001', 'nested', 'track02.srt'),
        ).existsSync(),
        isTrue,
      );
    });

    test('folderPrefix 为空（无作品号的散包）时落到根，不误判成绝对路径', () async {
      // 回归：曾拼成 '/rel' → sanitizeArchivePath 判绝对路径全部拒收，
      // 这种包一条也导不进来，用户看到的是「导入 0 条」。
      final archive = buildArchive({'a.lrc': '[00:00.00]a', 'sub/b.srt': 'b'});
      final plan = planArchive(archive: archive, sourceArchive: 'pack.zip');
      final written = await writeArchivePlan(
        plan: plan,
        destRoot: root,
        folderPrefix: '',
      );
      expect(written.length, 2);
      expect(File(p.join(root.path, 'a.lrc')).existsSync(), isTrue);
      expect(File(p.join(root.path, 'sub', 'b.srt')).existsSync(), isTrue);
    });

    test('folderPrefix 自身非法时不写出任何文件', () async {
      final archive = buildArchive({'a.lrc': '[00:00.00]x'});
      final plan = planArchive(archive: archive, sourceArchive: 'pack.zip');
      final stats = ArchivePlanStats();
      final written = await writeArchivePlan(
        plan: plan,
        destRoot: root,
        folderPrefix: '../escape',
        stats: stats,
      );
      expect(written, isEmpty);
      expect(stats.skippedUnsafe, 1);
      expect(root.listSync(), isEmpty);
    });

    test('实际字节数超上限时拒写（声明值合法、内容伪造的情形）', () async {
      final archive = Archive();
      // 声明 10 字节，实际给超限内容 → 计划阶段放行，写出阶段拦住。
      archive.add(
        ArchiveFile('f.lrc', 10, List<int>.filled(kMaxEntryBytes + 1, 65)),
      );
      final plan = planArchive(archive: archive, sourceArchive: 'pack.zip');
      expect(plan.entries.length, 1, reason: '声明值合法，计划阶段放行');
      final stats = ArchivePlanStats();
      final written = await writeArchivePlan(
        plan: plan,
        destRoot: root,
        folderPrefix: 'p',
        stats: stats,
      );
      expect(written, isEmpty);
      expect(stats.skippedTooBig, 1);
    });
  });
}

/// 用给定内容构造一个内存 Archive（key = 条目名，value = 文件文本内容）。
/// 内容按 UTF-8 编码，与真实字幕包一致。
Archive buildArchive(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    final bytes = utf8.encode(content);
    archive.add(ArchiveFile(name, bytes.length, bytes));
  });
  return archive;
}
