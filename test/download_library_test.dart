import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/services/download_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/online_playback.dart';
import 'package:kiko_local/src/services/playback_subtitles.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:kiko_local/src/utils/playback_helpers.dart';

Future<void> waitUntil(bool Function() predicate) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!predicate()) {
    if (DateTime.now().isAfter(end)) fail('queue did not settle');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  sqfliteFfiInit();
  late Directory root;
  late HttpServer server;
  late DownloadService service;
  late Database raw;
  late LocalLibraryDatabase db;
  late LibraryProvider library;
  var unavailable = false, requests = 0;
  late List<int> audio;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('rl_download_');
    raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 15,
      withBaseTables: true,
    );
    db = LocalLibraryDatabase.fromDatabase(raw);
    audio = await File('assets/demo/demo_track.m4a').readAsBytes();
    unavailable = false;
    requests = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      if (unavailable) {
        request.response.statusCode = 503;
        await request.response.close();
        return;
      }
      final content = request.uri.path.endsWith('.m4a')
          ? audio
          : utf8.encode('[00:00.00]sidecar');
      request.response.contentLength = content.length;
      request.response.add(content);
      await request.response.close();
    });
    service = DownloadService(downloadRoot: '${root.path}/downloads');
    SharedPreferences.setMockInitialValues({});
    library = LibraryProvider.forDatabase(db);
    await library.ready;
    service.onWorkReady = library.importDownloadedWork;
  });
  tearDown(() async {
    await service.close();
    await waitUntil(() => service.activeCount == 0);
    await server.close(force: true);
    library.dispose();
    await raw.close();
    await root.delete(recursive: true);
  });
  const work = OnlineWork(
    id: 919191,
    title: 'Downloaded work',
    sourceId: 'RJ00123456',
  );
  List<OnlineFileNode> tree() => [
    for (final disc in ['A', 'B'])
      OnlineFileNode(
        type: 'folder',
        title: disc,
        children: [
          OnlineFileNode(
            type: 'audio',
            title: '01.m4a',
            hash: 'audio-$disc',
            size: audio.length,
          ),
          OnlineFileNode(
            type: 'text',
            title: '01.m4a.lrc',
            hash: 'caption-$disc',
          ),
        ],
      ),
  ];
  String url(OnlineFileNode n) => 'http://127.0.0.1:${server.port}/${n.title}';

  test(
    'whole work keeps same-name folders, incremental IDs, offline playback and imported lyrics',
    () async {
      final other = Directory('${root.path}/unrelated/RJ998877')
        ..createSync(recursive: true);
      File('${other.path}/other.m4a').writeAsBytesSync(audio);
      await db.replaceAll(await LocalLibraryScanner().scanRoots([other.path]));
      final previous = (await db.queryWorks()).single;
      final oldNode = (await db.queryNodes(previous.id)).single;
      await service.enqueueWork(work, tree(), url);
      await waitUntil(() => service.workFor(work.id)?.localWorkId != null);
      expect(service.tasks.length, 4);
      expect(service.completedWorkIds(), {work.id});
      expect(library.roots, contains('${root.path}/downloads'));
      final works = await db.queryWorks();
      expect(works.length, 2);
      expect(
        works.firstWhere((w) => w.id == previous.id).rootPath,
        previous.rootPath,
      );
      expect((await db.queryNodes(previous.id)).single.id, oldNode.id);
      final local = works.firstWhere((w) => w.onlineWorkId == work.id);
      expect(local.rjCode, 'RJ123456');
      expect(local.title, work.title);
      expect(local.hasLyric, isTrue);
      final nodes = await db.queryNodes(local.id);
      expect(nodes.where((n) => n.name == '01.m4a').length, 2);
      final tracks = tracksOf(local, nodes);
      expect(tracks.every((t) => File(t.source).existsSync()), isTrue);
      expect(tracks.map((t) => t.relativePath).toSet(), {
        'A/01.m4a',
        'B/01.m4a',
      });
      expect(tracks.every((t) => t.onlineWorkId == work.id), isTrue);
      final imported = File('${root.path}/central.lrc')
        ..writeAsStringSync('[00:00.00]central');
      await db.subtitles.upsert([
        SubtitleEntry(
          path: imported.path,
          name: '01.m4a.lrc',
          directory: root.path,
          sizeBytes: imported.lengthSync(),
          modifiedAt: DateTime(2026),
          source: SubtitleSource.library,
          workKey: 'RJ00123456',
          matchKey: '01',
        ),
      ]);
      final entries = await db.subtitles.query(workKey: local.rjCode);
      final api = KikoeruApiService()..init('http://127.0.0.1:${server.port}');
      final online = await onlinePlaybackTracks(
        work: work,
        tree: tree(),
        api: api,
        localWork: local,
        localNodes: nodes,
      );
      expect(
        online.map((t) => t.source).toSet(),
        tracks.map((t) => t.source).toSet(),
      );
      for (final track in [...online, ...tracks]) {
        final loaded = await loadPlaybackSubtitle(
          track,
          entries: entries,
          readRemote: (_) async => throw StateError('offline'),
        );
        expect(loaded.source.origin, SubtitleOrigin.library);
        expect(loaded.lyrics!.lines.first.text, 'central');
      }
      final metadata =
          jsonDecode(
                File(
                  p.join(local.rootPath, 'metadata.json'),
                ).readAsStringSync(),
              )
              as Map;
      expect((metadata['rlplayer_files'] as List).length, 4);
    },
  );
  test(
    'HTTP failure cannot mark whole work downloaded; retry and restart keep work association',
    () async {
      unavailable = true;
      await service.enqueueWork(work, tree(), url);
      await waitUntil(() => service.isIdle);
      expect(
        service.tasks.every((t) => t.status == DownloadStatus.failed),
        isTrue,
      );
      expect(service.completedWorkIds(), isEmpty);
      expect(await db.queryWorks(), isEmpty);
      expect(
        await LocalLibraryScanner().scanRoots(['${root.path}/downloads']),
        isEmpty,
      );
      unavailable = false;
      for (final t in service.tasks) {
        await service.retry(t);
      }
      await waitUntil(() => service.workFor(work.id)?.localWorkId != null);
      final localId = service.workFor(work.id)!.localWorkId;
      await service.close();
      final importer = service.onWorkReady;
      service = DownloadService(downloadRoot: '${root.path}/downloads')
        ..onWorkReady = importer;
      await service.initialize();
      expect(service.workFor(work.id)!.localWorkId, localId);
      expect(
        service.tasks.every((t) => t.status == DownloadStatus.completed),
        isTrue,
      );
    },
  );
  test(
    'completed file corruption is detected after restart and repaired without new work IDs',
    () async {
      await service.enqueueWork(work, tree(), url);
      await waitUntil(() => service.workFor(work.id)?.localWorkId != null);
      final id = service.workFor(work.id)!.localWorkId;
      final target = File(
        p.join(service.tasks.first.rootPath, service.tasks.first.relativePath),
      );
      final length = target.lengthSync();
      await service.close();
      target.writeAsBytesSync(List.filled(length, 0));
      final before = requests;
      service = DownloadService(downloadRoot: '${root.path}/downloads')
        ..onWorkReady = library.importDownloadedWork;
      await service.initialize();
      await waitUntil(
        () => service.workFor(work.id)?.localWorkId != null && service.isIdle,
      );
      expect(requests, greaterThan(before));
      expect(service.workFor(work.id)!.localWorkId, id);
      expect(target.readAsBytesSync(), audio);
    },
  );
  test('import failure is visible and retry imports only this work', () async {
    service.onWorkReady = (_, _) async => throw StateError('DB busy');
    await service.enqueueWork(work, tree(), url);
    await waitUntil(
      () => service.isIdle && service.workFor(work.id)?.importError != null,
    );
    expect(service.completedWorkIds(), isEmpty);
    expect(await db.queryWorks(), isEmpty);
    service.onWorkReady = library.importDownloadedWork;
    await service.retryImport(work.id);
    expect(service.workFor(work.id)!.localWorkId, isNotNull);
    expect(service.workFor(work.id)!.importError, isNull);
  });
  test(
    'cancelled queued file stays incomplete until explicitly retried',
    () async {
      final nodes = [
        for (var i = 0; i < 8; i++)
          OnlineFileNode(type: 'audio', title: '$i.m4a', size: audio.length),
      ];
      await service.enqueueWork(work, nodes, url);
      final last = service.tasks.last;
      service.cancel(last);
      await waitUntil(() => service.isIdle);
      expect(last.status, DownloadStatus.cancelled);
      expect(service.completedWorkIds(), isEmpty);
      await service.retry(last);
      await waitUntil(() => service.workFor(work.id)?.localWorkId != null);
      expect(last.status, DownloadStatus.completed);
    },
  );
  test(
    'wrong expected length fails validation and leaves no playable file',
    () async {
      await service.enqueueWork(work, [
        OnlineFileNode(type: 'audio', title: 'bad.m4a', size: 12),
      ], url);
      await waitUntil(() => service.isIdle);
      expect(service.tasks.single.status, DownloadStatus.failed);
      expect(
        File(p.join(service.tasks.single.rootPath, 'bad.m4a')).existsSync(),
        isFalse,
      );
      expect(await db.queryWorks(), isEmpty);
    },
  );
  test(
    'path traversal and duplicate targets fail before any request is queued',
    () async {
      await expectLater(
        service.enqueueWork(work, const [
          OnlineFileNode(type: 'audio', title: '../escape.m4a'),
        ], url),
        throwsFormatException,
      );
      await expectLater(
        service.enqueueWork(work, const [
          OnlineFileNode(type: 'audio', title: 'same.m4a'),
          OnlineFileNode(type: 'audio', title: 'same.m4a'),
        ], url),
        throwsStateError,
      );
      expect(service.tasks, isEmpty);
      expect(requests, 0);
    },
  );
}
