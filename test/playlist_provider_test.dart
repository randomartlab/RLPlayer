import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/playlist_provider.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late LocalLibraryDatabase db;
  late LibraryProvider library;
  late List<(List<AudioTrack>, int)> played;
  late PlaylistProvider provider;

  ScannedWork workWith(String root, String title, int count) {
    return ScannedWork(
      title: title,
      rootPath: root,
      durationSeconds: 5,
      trackCount: count,
      hasLyric: false,
      hasSubtitle: false,
      nodes: [
        for (var i = 0; i < count; i++)
          ScannedNode(
            isDirectory: false,
            name: 'track0$i.mp3',
            relativePath: 'track0$i.mp3',
            parentPath: '',
            filePath: '$root/track0$i.mp3',
            durationSeconds: 5,
          ),
      ],
    );
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('playlist_test');
    final raw = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 17,
      withBaseTables: true,
    );
    db = LocalLibraryDatabase.fromDatabase(raw);
    final roots = <String>[];
    for (final name in ['a', 'b']) {
      final r = '${dir.path}/$name';
      await Directory(r).create();
      for (var i = 0; i < 3; i++) {
        await File('$r/track0$i.mp3').writeAsBytes([1, 2, 3]);
      }
      roots.add(r);
    }
    await db.replaceAll([workWith(roots[0], 'A', 3), workWith(roots[1], 'B', 3)]);
    library = LibraryProvider.forDatabase(db, coversDirectory: dir);
    await library.ready;
    played = [];
    provider = PlaylistProvider(
      library: library,
      playQueue: (tracks, index) async => played.add((tracks, index)),
    );
    await provider.refresh();
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('create rejects empty and duplicate names', () async {
    expect(await provider.create('  '), isNull);
    final a = await provider.create('Fav');
    expect(a, isNotNull);
    expect(await provider.create('fav'), isNull);
    expect(await provider.create('Other'), isNotNull);
    expect(provider.nameError('fav', excludeId: a!.id), isNull);
    expect(provider.nameError('Other', excludeId: a.id), isNotNull);
  });

  test('addTrack is idempotent and membership reflects it', () async {
    final list = (await provider.create('L'))!;
    final work = library.works.first;
    final nodes = await library.nodesOf(work);
    expect(await provider.addTrack(list.id, work, nodes.first), isTrue);
    expect(await provider.addTrack(list.id, work, nodes.first), isFalse);
    expect(await provider.playlistIdsForTrack('node_${nodes.first.id}'), {
      list.id,
    });
    await provider.removeTrack(list.id, 'node_${nodes.first.id}');
    expect(await provider.playlistIdsForTrack('node_${nodes.first.id}'), isEmpty);
    expect((await provider.itemsOf(list.id)).length, 0);
  });

  test('playAll enqueues only the playlist items, not whole works', () async {
    final list = (await provider.create('Mix'))!;
    final workA = library.works.firstWhere((w) => w.title == 'A');
    final workB = library.works.firstWhere((w) => w.title == 'B');
    final nodesA = await library.nodesOf(workA);
    final nodesB = await library.nodesOf(workB);
    await provider.addTrack(list.id, workA, nodesA[1]);
    await provider.addTrack(list.id, workB, nodesB[2]);
    final count = await provider.playAll(list.id);
    expect(count, 2);
    expect(played.single.$1.length, 2);
    expect(played.single.$1.first.title, contains('track01'));
    expect(played.single.$1.last.title, contains('track02'));
    expect(played.single.$2, 0);
    await provider.playAll(list.id, startIndex: 1);
    expect(played.last.$2, 1);
  });

  test('remove then restore keeps original order', () async {
    final list = (await provider.create('Order'))!;
    final work = library.works.first;
    final nodes = await library.nodesOf(work);
    for (final n in nodes) {
      await provider.addTrack(list.id, work, n);
    }
    final before = await provider.itemsOf(list.id);
    final snapshot = await provider.removeItemForUndo(before[1]);
    expect(snapshot, isNotNull);
    expect((await provider.itemsOf(list.id)).map((i) => i.trackKey), [
      before[0].trackKey,
      before[2].trackKey,
    ]);
    await provider.restoreItem(snapshot!);
    expect((await provider.itemsOf(list.id)).map((i) => i.trackKey), [
      before[0].trackKey,
      before[1].trackKey,
      before[2].trackKey,
    ]);
  });

  test('renaming trims and rejects empty or duplicate names', () async {
    final a = (await provider.create('One'))!;
    final b = (await provider.create('Two'))!;
    expect(await provider.rename(a.id, '  '), isFalse);
    expect(await provider.rename(a.id, 'Two'), isFalse);
    expect(await provider.rename(a.id, '  Uno  '), isTrue);
    final names = {for (final p in provider.playlists) p.id: p.name};
    expect(names[a.id], 'Uno');
    expect(names[b.id], 'Two');
  });
}
