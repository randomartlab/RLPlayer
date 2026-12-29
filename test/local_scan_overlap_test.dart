import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/screens/works_screen.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/services/work_identity.dart';
import 'package:kiko_local/src/widgets/enhanced_work_card.dart';
import 'package:kiko_local/src/widgets/scan_notice.dart';
import 'package:kiko_local/src/widgets/storage_access_prompt.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 扫描器在 `scanRoots` 入口处挂起，用来制造「在途重扫」。
class _GatedScanner extends LocalLibraryScanner {
  _GatedScanner(this.started, this.gate, {super.embeddedCoverDir});

  final Completer<void> started;
  final Completer<void> gate;

  @override
  Future<List<ScannedWork>> scanRoots(List<String> rootPaths) async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    return super.scanRoots(rootPaths);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory temp;

  /// 用例 D 锁过的目录；tearDown 不能递归 list（锁目录会抛权限异常）。
  final List<String> lockedDirs = [];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('kiko_scan_overlap_');
  });

  tearDown(() async {
    for (final path in lockedDirs) {
      Process.runSync('chmod', ['755', path]);
    }
    lockedDirs.clear();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  Future<File> audio(String relative) async {
    final file = File(p.join(temp.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(200000, 0));
    return file;
  }

  var dbSeq = 0;

  Future<LibraryProvider> openLibrary({
    LocalLibraryScanner Function(Directory coversDir)? scannerFactory,
  }) async {
    // ffi 的 `:memory:` 在 singleInstance 下是同一张库，一次测试开两次会撞表。
    final raw = await databaseFactoryFfi.openDatabase(
      p.join(temp.path, 'lib-${dbSeq++}.db'),
    );
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 16,
      withBaseTables: true,
    );
    final library = LibraryProvider.forDatabase(
      LocalLibraryDatabase.fromDatabase(raw),
      coversDirectory: Directory(p.join(temp.path, 'covers')),
      scannerFactory: scannerFactory,
    );
    await library.ready;
    return library;
  }

  test('用例 A：重叠根按 rootPath 去重，保留更具体的来源根', () async {
    final child = p.join(temp.path, 'RJ交付-20261218', '12.19');
    await audio('RJ交付-20261218/12.19/RJ01781490 诱惑怪人/1.mp3');
    await audio('RJ交付-20261218/12.19/RJ01715836 事务性受虐治疗/1.mp3');
    final parent = p.join(temp.path, 'RJ交付-20261218');

    for (final order in [
      [parent, child],
      [child, parent],
    ]) {
      final scanner = LocalLibraryScanner();
      final works = await scanner.scanRoots(order);
      expect(works, hasLength(2), reason: '顺序 $order');
      expect(works.every((w) => w.sourceRoot == child), isTrue);
      expect(scanner.summary.worksBuilt, 4);
      expect(scanner.summary.duplicateWorksMerged, 2);
    }
  });

  test('用例 B：已有作品时新增日期目录且根重叠，不因唯一索引回滚', () async {
    final base = p.join(temp.path, 'RJ交付-20261218');
    await audio('RJ交付-20261218/12.17/RJ00000001 旧作/1.mp3');
    final library = await openLibrary();
    expect(await library.addRoot(base), isTrue);
    await library.rescan();
    expect(library.works, hasLength(1));
    expect(library.lastScanOutcome, ScanOutcome.completed);

    final child = p.join(base, '12.19');
    await audio('RJ交付-20261218/12.19/RJ00000002 新作/1.mp3');
    expect(await library.addRoot(child), isTrue);
    await library.rescan();

    expect(library.works, hasLength(2));
    expect(library.lastScanError, isNull);
    expect(library.lastScanOutcome, ScanOutcome.completed);
    expect(library.lastScannedWorks, 2);
    expect(library.lastScanAdded, 1);
    final fresh = library.works.singleWhere((w) => w.rjCode == 'RJ00000002');
    final old = library.works.singleWhere((w) => w.rjCode == 'RJ00000001');
    expect(fresh.sourceRoot, child);
    expect(old.sourceRoot, base);
  });

  test('用例 C：在途重扫排队，后加入的根不会被丢掉', () async {
    final rootA = p.join(temp.path, 'a');
    final rootB = p.join(temp.path, 'b');
    await audio('a/RJ00000001 甲/1.mp3');
    await audio('b/RJ00000002 乙/1.mp3');
    final started = Completer<void>();
    final gate = Completer<void>();
    final library = await openLibrary(
      scannerFactory: (coversDir) =>
          _GatedScanner(started, gate, embeddedCoverDir: coversDir),
    );

    expect(await library.addRoot(rootA), isTrue);
    final first = library.rescan();
    await started.future;
    expect(await library.addRoot(rootB), isTrue);
    final pending = library.rescan();
    gate.complete();
    await first;
    await pending;

    expect(library.works, hasLength(2));
    expect(library.lastScanOutcome, ScanOutcome.completed);
    expect(library.lastScanError, isNull);
  });

  test('用例 D：不可读子目录被跳过，其下旧作品不被清理', () async {
    final base = temp.path;
    final locked = p.join(base, '12.17', 'RJ00000001 旧作');
    await audio('12.17/RJ00000001 旧作/1.mp3');
    await audio('12.17/RJ00000002 旧作二/1.mp3');
    final library = await openLibrary();
    expect(await library.addRoot(base), isTrue);
    await library.rescan();
    expect(library.works, hasLength(2));

    final chmod = Process.runSync('chmod', ['000', locked]);
    expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
    lockedDirs.add(locked);
    // root 进程 chmod 000 仍然可读，这种环境造不出不可读目录。
    var readable = true;
    try {
      await for (final _ in Directory(locked).list()) {}
      readable = true;
    } on FileSystemException {
      readable = false;
    }
    if (readable) {
      markTestSkipped('测试进程为 root，chmod 000 无法制造不可读目录');
      return;
    }

    await audio('12.19/RJ00000003 新作/1.mp3');
    await library.rescan();

    expect(library.works, hasLength(3));
    expect(library.lastScanError, isNull);
    expect(library.lastScanOutcome, ScanOutcome.completed);
    expect(library.lastScanAdded, 1);
    final summary = library.lastScanSummary!;
    expect(summary.skippedDirectories, greaterThanOrEqualTo(1));
    expect(summary.skippedPaths, contains(locked));
  });

  test('用例 G：不可读音频和封面只跳过该文件，不阻断作品', () async {
    final base = p.join(temp.path, 'RJ交付-20261218');
    const workDir = 'RJ交付-20261218/12.19/RJ00000004 部分不可读';
    final workPath = p.join(temp.path, workDir);
    final audioPath = p.join(workPath, '1.mp3');
    await audio('$workDir/1.mp3');
    await audio('$workDir/2.mp3');
    final cover = File(p.join(workPath, 'cover.jpg'));
    await cover.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(600, 0)]);

    final scanner = LocalLibraryScanner()
      ..onProgress = (path, found) {
        // 目录列举完成后、_buildWork 读取文件前删掉一个音频和封面，
        // 让 File.length() 真的抛 FileSystemException（stat 不受 chmod 000 影响）。
        if (path == workPath) {
          File(audioPath).deleteSync();
          cover.deleteSync();
        }
      };
    final works = await scanner.scanRoots([base]);

    expect(works, hasLength(1));
    final work = works.single;
    expect(work.rjCode, 'RJ00000004');
    expect(work.title, '部分不可读');
    expect(work.trackCount, 1);
    expect(work.coverSource, CoverSource.placeholder);
    expect(work.coverPath, isNull);
    final audioNames = work.nodes
        .where((n) => !n.isDirectory && n.filePath?.endsWith('.mp3') == true)
        .map((n) => n.name)
        .toList();
    expect(audioNames, ['2.mp3']);
  });

  test('用例 E：整盘根被拒绝，路径规范化去掉末尾斜杠', () async {
    expect(normalizeRootPath('/storage/emulated/0/'), '/storage/emulated/0');
    expect(normalizeRootPath('/a/b///'), '/a/b');
    expect(normalizeRootPath('/'), '/');
    for (final root in [
      '/storage/emulated/0',
      '/sdcard',
      '/storage/self/primary',
    ]) {
      expect(isWholeStorageRoot(root), isTrue, reason: root);
    }
    expect(isWholeStorageRoot('/storage/emulated/0/音声'), isFalse);
    expect(isWholeStorageRoot('/sdcard/Download/x'), isFalse);

    final library = await openLibrary();
    expect(await library.addRoot('/storage/emulated/0'), isFalse);
    expect(library.roots, isEmpty);
  });

  test('用例 H：本地有信息量标题不被网络标题覆盖，纯编号才用网络标题兜底', () {
    expect(isBareWorkTitle('中文作品专辑名', 'RJ01699648'), isFalse);
    expect(isBareWorkTitle('RJ01699648', 'RJ1699648'), isTrue);
    expect(isBareWorkTitle('', 'RJ1699648'), isTrue);
    expect(isBareWorkTitle('RJ00000001', 'RJ00000002'), isFalse);
  });

  testWidgets('用例 H：本地库卡片显示文件夹中文标题而不是网络日文标题', (tester) async {
    late LibraryProvider library;
    await tester.runAsync(() async {
      library = await openLibrary();
      await library.database!.replaceAll([
        ScannedWork(
          rjCode: 'RJ01699648',
          title: '中文文件夹专辑名',
          rootPath: p.join(temp.path, 'RJ01699648 中文文件夹专辑名'),
          durationSeconds: null,
          trackCount: 1,
          hasLyric: false,
          hasSubtitle: false,
          nodes: const [],
        ),
      ]);
      await library.database!.upsertNetMeta(
        NetMeta(
          rjCode: 'RJ01699648',
          netTitle: '日本語ネットタイトル',
          fetchedAt: DateTime.now(),
        ),
      );
      await library.reloadWorks();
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
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 180,
                child: EnhancedWorkCard(
                  work: library.works.single,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('中文文件夹专辑名'), findsOneWidget);
    expect(find.text('日本語ネットタイトル'), findsNothing);
    subtitles.dispose();
    library.dispose();
  });

  test('用例 F：缺失的扫描根失败可见，旧作品保留', () async {
    final base = p.join(temp.path, 'RJ交付-20261218');
    await audio('RJ交付-20261218/12.17/RJ00000001 旧作/1.mp3');
    final library = await openLibrary();
    expect(await library.addRoot(base), isTrue);
    await library.rescan();
    expect(library.works, hasLength(1));

    await Directory(base).delete(recursive: true);
    await library.rescan();

    expect(library.works, hasLength(1));
    expect(library.lastScanOutcome, ScanOutcome.failed);
    expect(library.lastScanError, contains('扫描根目录不存在'));
    expect(library.lastScanAdded, 0);
  });

  testWidgets('用例 F：失败提示卡片与空库诊断文案', (tester) async {
    // testWidgets 在 FakeAsync 里跑，真实文件 IO 必须包进 runAsync，否则 await 不返回。
    late LibraryProvider failed;
    late LibraryProvider empty;
    await tester.runAsync(() async {
      final base = p.join(temp.path, 'gone');
      await Directory(base).create();
      failed = await openLibrary();
      expect(await failed.addRoot(base), isTrue);
      await Directory(base).delete(recursive: true);
      await failed.rescan();

      final emptyDir = Directory(p.join(temp.path, 'empty'))..createSync();
      empty = await openLibrary();
      expect(await empty.addRoot(emptyDir.path), isTrue);
      await empty.rescan();
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryProvider>.value(
        value: failed,
        child: const MaterialApp(home: Scaffold(body: ScanNoticeCard())),
      ),
    );
    expect(find.textContaining('扫描出错：'), findsOneWidget);
    expect(find.text('重新扫描'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryProvider>.value(
        value: empty,
        child: const MaterialApp(home: WorksScreen()),
      ),
    );
    await tester.pump();
    expect(
      find.textContaining(
        '扫描完成但未发现作品：目录 1 个，条目 0 个，音频 0 个（小文件过滤 0 个，不可读目录 0 个）',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('上次扫描完成但未发现作品'), findsNothing);

    late BuildContext ctx;
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryProvider>.value(
        value: failed,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() => requestLibraryScan(ctx));
    await tester.pump();
    expect(find.textContaining('扫描出错：'), findsWidgets);
  });
}
