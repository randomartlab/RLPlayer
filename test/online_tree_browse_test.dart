import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/online_provider.dart';
import 'package:kiko_local/src/providers/review_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/screens/online_work_detail_screen.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/online_file_paths.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/file_tree_controls.dart';
import 'package:kiko_local/src/widgets/work_file_row.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'browse_refresh_regression_test.dart'
    show
        BrowseApi,
        BrowseCoverCache,
        BrowseMirror,
        BrowseSubtitles,
        fixtureWork;
import 'work_detail_lifecycle_test.dart' show RecordingAudio;

const _deep = OnlineFileNode(
  type: 'folder',
  title: '深层',
  children: [
    OnlineFileNode(
      type: 'folder',
      title: '第二层',
      children: [
        OnlineFileNode(
          type: 'folder',
          title: '第三层',
          children: [
            OnlineFileNode(
              type: 'folder',
              title: '第四层',
              children: [
                OnlineFileNode(type: 'audio', title: '深层音轨.mp3', hash: 'deep'),
              ],
            ),
          ],
        ),
      ],
    ),
  ],
);
const _downloaded = OnlineFileNode(
  type: 'audio',
  title: '01.mp3',
  hash: 'downloaded',
);
const _streamed = OnlineFileNode(
  type: 'audio',
  title: '01.mp3',
  hash: 'streamed',
  size: 2048,
);
const _bad = OnlineFileNode(type: 'audio', title: '00.mp3', hash: 'unusable');
const _discA = OnlineFileNode(
  type: 'folder',
  title: 'Disc A',
  children: [_bad, _downloaded],
);
const _discB = OnlineFileNode(
  type: 'folder',
  title: 'Disc B',
  children: [_streamed],
);
const _unsafe = OnlineFileNode(
  type: 'folder',
  title: '..',
  children: [
    OnlineFileNode(type: 'audio', title: '坏路径音轨.mp3', hash: 'not-a-disk-path'),
  ],
);
const _other = OnlineWork(id: 654321, sourceId: 'RJ654321', title: '另一个作品');

class _TreeApi extends BrowseApi {
  Object? detailError;
  final unavailable = {'unusable'};
  final forcedTrackLoads = <bool>[];
  List<OnlineFileNode> otherTree = const [];

  @override
  Future<OnlineWork> getWork(int id) async {
    if (id == _other.id) return _other;
    if (detailError != null) throw detailError!;
    final work = await super.getWork(id);
    return OnlineWork(id: work.id, sourceId: work.sourceId, title: '完整作品资料');
  }

  @override
  Future<List<OnlineFileNode>> getTracks(int id, {bool force = false}) async {
    forcedTrackLoads.add(force);
    return id == _other.id ? otherTree : super.getTracks(id, force: force);
  }

  @override
  String nodeStreamUrl(OnlineFileNode node) {
    if (unavailable.contains(node.hash)) {
      throw StateError('fixture has no playable source');
    }
    return super.nodeStreamUrl(node);
  }
}

class _TreeLibrary extends LibraryProvider {
  _TreeLibrary(super.database) : super.forDatabase();

  Completer<List<FileNode>>? nextNodes;
  int pausedLookups = 0;
  List<FileNode> extraNodes = const [];

  @override
  Future<List<FileNode>> nodesOf(Work work) async {
    if (nextNodes case final gate?) {
      nextNodes = null;
      pausedLookups++;
      return gate.future;
    }
    return [...await super.nodesOf(work), ...extraNodes];
  }
}

class _TreeAudio extends RecordingAudio {
  int handoffs = 0;

  @override
  Future<void> playTracks(List<AudioTrack> tracks, {int initialIndex = 0}) {
    handoffs++;
    return super.playTracks(tracks, initialIndex: initialIndex);
  }
}

class _PlayerPushes extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'browser availability cannot weaken strict download path validation',
    () {
      const duplicate = [
        OnlineFileNode(type: 'folder', title: 'disc', children: [_downloaded]),
        OnlineFileNode(type: 'folder', title: 'disc', children: [_streamed]),
      ];
      expect(() => onlineFilePaths([_discA, _unsafe]), throwsFormatException);
      expect(() => onlineFilePaths(duplicate), throwsStateError);
      expect(
        onlineFilePaths([_discA, _unsafe], skipUnavailable: true)[_downloaded],
        'Disc A/01.mp3',
      );
      expect(onlineFilePaths(duplicate, skipUnavailable: true), isEmpty);
    },
  );

  void treeTest(
    String description,
    Future<void> Function(
      WidgetTester tester,
      _TreeApi api,
      _TreeLibrary library,
      _TreeAudio audio,
      ValueNotifier<OnlineWork> selected,
      GlobalKey<NavigatorState> navigator,
      _PlayerPushes observer,
      File local,
      Future<void> Function(Finder) ready,
      Future<void> Function(Finder) reveal,
      Future<void> Function(Finder) tap,
    ) run, {
    void Function(_TreeApi, _TreeLibrary, File)? configure,
  }) {
    testWidgets(description, (tester) async {
      SharedPreferences.setMockInitialValues({});
      CachedNetworkImageProvider.defaultCacheManager = BrowseCoverCache();
      final temp = Directory.systemTemp.createTempSync('rl-online-tree-');
      late Database sql;
      late _TreeLibrary library;
      late LocalLibraryDatabase db;
      final local = File('${temp.path}/downloaded.mp3')
        ..writeAsStringSync('fixture');
      await tester.runAsync(() async {
        sql = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        await LocalLibraryDatabase.runMigrations(
          sql,
          from: 1,
          to: 16,
          withBaseTables: true,
        );
        db = LocalLibraryDatabase.fromDatabase(sql);
        await db.replaceAll([
          ScannedWork(
            title: fixtureWork.title,
            rjCode: fixtureWork.rjCode,
            onlineWorkId: fixtureWork.id,
            rootPath: temp.path,
            durationSeconds: null,
            trackCount: 1,
            hasLyric: false,
            hasSubtitle: false,
            nodes: [
              ScannedNode(
                isDirectory: false,
                name: '01.mp3',
                relativePath: 'Disc A/01.mp3',
                parentPath: 'Disc A',
                filePath: local.path,
              ),
            ],
          ),
        ]);
        library = _TreeLibrary(db);
        await library.ready;
        await PrivacyModeStore.instance.reloadForTest();
      });
      final api = _TreeApi()
        ..init('http://fixture.test')
        ..tree = const [_unsafe, _deep, _discB, _discA];
      configure?.call(api, library, local);
      final mirror = BrowseMirror(api);
      final online = OnlineProvider(mirror: mirror, library: library);
      final subtitles = BrowseSubtitles(db);
      final reviews = ReviewProvider(mirror, library);
      final audio = _TreeAudio();
      final selected = ValueNotifier(fixtureWork);
      final navigator = GlobalKey<NavigatorState>();
      final observer = _PlayerPushes();
      addTearDown(() async {
        selected.dispose();
        audio.dispose();
        reviews.dispose();
        subtitles.dispose();
        online.dispose();
        mirror.dispose();
        api.close();
        library.dispose();
        await sql.close();
        await temp.delete(recursive: true);
      });
      tester.view.physicalSize = const Size(390, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LibraryProvider>.value(value: library),
            ChangeNotifierProvider<MirrorProvider>.value(value: mirror),
            ChangeNotifierProvider.value(value: online),
            ChangeNotifierProvider.value(value: reviews),
            ChangeNotifierProvider<SubtitleLibraryProvider>.value(
              value: subtitles,
            ),
            ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
            ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            navigatorObservers: [observer],
            theme: AppTheme.lightTheme(null),
            home: ValueListenableBuilder<OnlineWork>(
              valueListenable: selected,
              builder: (_, work, _) => OnlineWorkDetailScreen(work: work),
            ),
          ),
        ),
      );

      Future<void> ready(Finder finder) async {
        for (var i = 0; i < 20 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        expect(finder, findsWidgets);
      }

      Future<void> reveal(Finder finder) async {
        await tester.scrollUntilVisible(
          finder,
          180,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 15,
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(Finder finder) async {
        await reveal(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await run(tester, api, library, audio, selected, navigator, observer,
          local, ready, reveal, tap);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  Future<void> awaitHandoff(WidgetTester tester, _TreeAudio audio) async {
    // Check the handoff before the route mounts the real player backend.
    for (var i = 0; i < 20 && audio.lastTracks == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.idle();
    }
    expect(audio.lastTracks, isNotNull);
  }

  treeTest(
    'online browse and tree keep original branches, sources and final queue indexes',
    (tester, api, _, audio, selected, navigator, observer, local, ready, reveal, tap) async {
      final toolbar = find.byType(FileTreeToolbar);
      final crumbs = find.byType(FileTreeBreadcrumbs);
      Future<void> play(Finder finder, int index, String source) async {
        await reveal(finder);
        final previous = audio.handoffs;
        await tester.runAsync(() => tester.tap(finder));
        await awaitHandoff(tester, audio);
        expect(audio.handoffs, previous + 1);
        expect(observer.pushes, previous + 1);
        expect(audio.lastTracks?.map((track) => track.relativePath), [
          'Disc A/01.mp3',
          'Disc B/01.mp3',
          '深层/第二层/第三层/第四层/深层音轨.mp3',
        ]);
        expect(audio.lastInitialIndex, index);
        expect(audio.lastTracks![index].source, source);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        audio.lastTracks = null;
      }

      await ready(toolbar);
      expect(tester.widget<FileTreeToolbar>(toolbar).mode, FileTreeMode.browse);
      expect(find.byTooltip('播放此目录'), findsNothing);
      await tap(find.text('Disc A'));
      expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels, [
        '根目录',
        'Disc A',
      ]);
      await tester.runAsync(() async {
        await tester.tap(find.text('00'));
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.idle();
      expect(audio.lastTracks, isNull);
      expect(navigator.currentState!.canPop(), isFalse);
      await play(find.text('01'), 0, local.path);
      await tap(find.byTooltip('上一层'));
      await tap(find.text('Disc B'));
      await play(find.text('01'), 1, api.nodeStreamUrl(_streamed));

      await tap(find.text('树形'));
      await tap(find.text('展开全部'));
      final rows = tester
          .widgetList<WorkFileRow>(find.byType(WorkFileRow))
          .toList();
      expect(rows.every((row) => row.dense), isTrue);
      final invalid = find.widgetWithText(WorkFileRow, '坏路径音轨');
      expect(tester.widget<WorkFileRow>(invalid).onTap, isNull);
      final copies = find.text('01');
      expect(copies, findsNWidgets(2));
      final downloadedRow = find.byWidgetPredicate(
        (w) => w is WorkFileRow && w.name == '01' && w.metadata.contains('已下载'),
      );
      final streamedRow = find.byWidgetPredicate(
        (w) =>
            w is WorkFileRow && w.name == '01' && !w.metadata.contains('已下载'),
      );
      await play(downloadedRow, 0, local.path);
      await play(streamedRow, 1, api.nodeStreamUrl(_streamed));

      await tap(find.text('逐层'));
      await tap(find.byTooltip('上一层'));
      await tap(find.text('深层'));
      await tap(find.text('第二层'));
      await tap(find.text('第三层'));
      await tap(find.text('第四层'));
      expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels.last, '第四层');
      api.tree = const [
        OnlineFileNode(
          type: 'folder',
          title: '深层',
          children: [OnlineFileNode(type: 'folder', title: '第二层')],
        ),
      ];
      final refresh = tester.widget<RefreshIndicator>(
        find.byType(RefreshIndicator),
      );
      await tester.runAsync(refresh.onRefresh);
      await tester.pumpAndSettle();
      expect(tester.widget<FileTreeBreadcrumbs>(crumbs).labels, [
        '根目录',
        '深层',
        '第二层',
      ]);
      expect(find.text('此目录为空'), findsOneWidget);
      selected.value = _other;
      await tester.pump();
      await ready(toolbar);
      expect(find.text('第二层'), findsNothing);
      expect(tester.widget<FileTreeToolbar>(toolbar).mode, FileTreeMode.tree);
      expect(find.text('此目录为空'), findsOneWidget);
    },
  );

  const retryText = '更新失败，保留当前内容 · 点击重试';
  final inline = find.widgetWithText(FilledButton, '播放全部');
  final shortcut = find.byTooltip('播放全部');
  final toolbar = find.byType(FileTreeToolbar);
  final row01 = find.widgetWithText(WorkFileRow, '01');

  Future<ScrollPosition> scrollPastInline(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 500);
    await tester.pumpAndSettle();
    final button = tester.renderObject<RenderBox>(inline);
    final threshold = RenderAbstractViewport.of(button).getOffsetToReveal(
      button,
      0,
      rect: Rect.fromLTWH(0, button.size.height, button.size.width, 0),
    ).offset;
    final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(position.maxScrollExtent, greaterThan(threshold));
    position.jumpTo(threshold + 1);
    await tester.pumpAndSettle();
    return position;
  }

  for (final action in ['row', 'inline', 'shortcut']) {
    treeTest(
      'metadata failure leaves $action playback on the same work and retry intact',
      configure: (api, _, _) => api.detailError = StateError('metadata offline'),
      (tester, api, _, audio, _, navigator, observer, local, ready, reveal, tap) async {
        await ready(toolbar);
        expect(find.text(retryText), findsOneWidget);
        final Finder actionFinder;
        switch (action) {
          case 'row':
            await tap(find.text('Disc A'));
            actionFinder = row01;
          case 'inline':
            actionFinder = inline;
            expect(shortcut, findsNothing);
          default:
            expect(inline, findsOneWidget);
            await scrollPastInline(tester);
            expect(inline.hitTestable(), findsNothing);
            actionFinder = shortcut;
        }
        expect(actionFinder.hitTestable(), findsOneWidget);
        await tester.runAsync(() => tester.tap(actionFinder));
        await awaitHandoff(tester, audio);
        final first = audio.lastTracks!.first;
        expect(first.artist, fixtureWork.title);
        expect(first.onlineWorkId, fixtureWork.id);
        expect(first.rjCode, fixtureWork.rjCode);
        expect(first.source, local.path);
        expect(first.relativePath, 'Disc A/01.mp3');
        expect(audio.lastInitialIndex, 0);
        expect(audio.handoffs, 1);
        expect(observer.pushes, 1);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();

        api.detailError = null;
        await tester.runAsync(() => tester.tap(find.text(retryText)));
        await ready(find.textContaining('完整作品资料'));
        expect(find.text(retryText), findsNothing);
        expect(api.forcedTrackLoads, [false, true]);
      },
    );
  }

  treeTest(
    'initial tracks failure keeps metadata; failed refresh retains tree and retry updates it',
    configure: (api, _, _) => api.trackError = StateError('tracks offline'),
    (tester, api, _, _, _, _, _, _, ready, reveal, tap) async {
      await ready(find.text(retryText));
      expect(find.textContaining('完整作品资料'), findsWidgets);
      expect(inline, findsNothing);
      expect(shortcut, findsNothing);

      Future<void> retry() async {
        await tester.runAsync(() => tester.tap(find.text(retryText)));
        await ready(toolbar);
        for (var i = 0; i < 20 && find.text(retryText).evaluate().isNotEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
          await tester.pump();
        }
        expect(find.text(retryText), findsNothing);
      }

      api.trackError = null;
      await retry();
      await tap(find.text('树形'));
      await tap(find.text('逐层'));
      await tap(find.text('Disc B'));
      expect(row01, findsOneWidget);
      api.trackError = StateError('refresh offline');
      final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
      await tester.runAsync(refresh.onRefresh);
      await tester.pumpAndSettle();
      expect(find.text(retryText), findsOneWidget);
      expect(row01, findsOneWidget);
      expect(tester.widget<WorkFileRow>(row01).onTap, isNotNull);
      expect(tester.widget<FileTreeBreadcrumbs>(find.byType(FileTreeBreadcrumbs)).labels, ['根目录', 'Disc B']);

      api
        ..trackError = null
        ..tree = const [OnlineFileNode(type: 'folder', title: 'Disc B', children: [OnlineFileNode(type: 'audio', title: '02.mp3', hash: 'new')])];
      await retry();
      expect(row01, findsNothing);
      expect(find.widgetWithText(WorkFileRow, '02'), findsOneWidget);
      expect(api.forcedTrackLoads, [false, true, true, true]);
    },
  );

  treeTest(
    'a selected remote resource becoming invalid explains why without playing the next track',
    (tester, api, _, audio, _, navigator, observer, _, ready, reveal, tap) async {
      await ready(toolbar);
      await tap(find.text('Disc B'));
      await reveal(row01);
      expect(tester.widget<WorkFileRow>(row01).onTap, isNotNull);
      api.unavailable.add('streamed');
      await tester.runAsync(() async {
        await tester.tap(row01);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(audio.handoffs, 0);
      expect(observer.pushes, 0);
      expect(navigator.currentState!.canPop(), isFalse);
      expect(find.textContaining('所选音轨已不可播放'), findsOneWidget);
    },
  );

  treeTest(
    'work switch while local queue lookup is pending cannot hand off the old queue',
    configure: (api, _, _) => api.otherTree = api.tree,
    (tester, _, library, audio, selected, navigator, observer, _, ready, reveal, tap) async {
      await ready(toolbar);
      await tap(find.text('Disc B'));
      final gate = library.nextNodes = Completer<List<FileNode>>();
      await tester.tap(row01);
      expect(library.pausedLookups, 1);
      selected.value = _other;
      await tester.pump();
      await ready(toolbar);
      expect(find.text(_other.rjCode), findsOneWidget);
      gate.complete([]);
      await tester.idle();
      expect(audio.handoffs, 0);
      expect(observer.pushes, 0);
      expect(navigator.currentState!.canPop(), isFalse);
    },
  );

  treeTest(
    'only usable sources enable rows and either play-all presentation',
    configure: (api, library, local) {
      const fallbackOnly = OnlineFileNode(type: 'audio', title: 'fallback.mp3');
      final video = File('${local.parent.path}/00.mp4')..writeAsStringSync('video');
      final fallback = File('${local.parent.path}/fallback.flac')..writeAsStringSync('audio');
      api.tree = const [_bad, fallbackOnly];
      library.extraNodes = [
        FileNode(id: 100, workId: fixtureWork.id, isDirectory: false, name: '00.mp4', relativePath: '00.mp3', parentPath: '', filePath: video.path, isVideoFile: true),
        FileNode(id: 101, workId: fixtureWork.id, isDirectory: false, name: 'fallback.flac', relativePath: 'extras/fallback.flac', parentPath: 'extras', filePath: fallback.path),
      ];
    },
    (tester, api, library, _, _, _, _, local, ready, reveal, _) async {
      await ready(toolbar);
      expect(inline.hitTestable(), findsOneWidget);
      final invalid = find.widgetWithText(WorkFileRow, '00');
      final fallback = find.widgetWithText(WorkFileRow, 'fallback');
      await reveal(fallback);
      expect(tester.widget<WorkFileRow>(invalid).onTap, isNull);
      expect(tester.widget<WorkFileRow>(invalid).metadata, isNot(contains('已下载')));
      expect(tester.widget<WorkFileRow>(fallback).onTap, isNotNull);
      final position = await scrollPastInline(tester);
      expect(shortcut.hitTestable(), findsOneWidget);

      File(library.extraNodes.last.filePath!).deleteSync();
      final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
      await tester.runAsync(refresh.onRefresh);
      await tester.pumpAndSettle();
      expect(shortcut, findsNothing);
      position.jumpTo(position.minScrollExtent);
      await tester.pumpAndSettle();
      expect(inline, findsNothing);
      await reveal(fallback);
      expect(tester.widget<WorkFileRow>(fallback).onTap, isNull);
    },
  );
}
