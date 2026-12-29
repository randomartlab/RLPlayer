import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_reindexer.dart';
import 'package:kiko_local/src/services/subtitle_library_service.dart' as lib;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database raw;
  late LocalLibraryDatabase db;
  late Directory root;
  SubtitleEntry entry(String name, {String work = 'RJ0123456'}) =>
      SubtitleEntry(
        path: '${root.path}/$work/$name',
        name: name,
        directory: work,
        relativePath: '$work/$name',
        sizeBytes: 30,
        modifiedAt: DateTime(2026),
        source: SubtitleSource.library,
        workKey: work,
        matchKey: name.split('.').first,
        libraryRoot: root.path,
      );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('subtitle-safe-');
    raw = await databaseFactoryFfi.openDatabase('${root.path}/index.db');
    await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
    db = LocalLibraryDatabase.fromDatabase(raw);
  });
  tearDown(() async {
    await raw.close();
    await root.delete(recursive: true);
  });

  test(
    'legacy match keys upgrade in place, preserve bindings and return more than forty candidates',
    () async {
      await db.subtitles.upsert([
        for (var i = 0; i < 75; i++)
          SubtitleEntry(
            path: '${root.path}/$i/track.lrc',
            name: 'ＴＲＡＣＫ ０１.wav.zh-CN.lrc',
            directory: 'RJ123456',
            relativePath: 'RJ123456/$i/ＴＲＡＣＫ ０１.wav.zh-CN.lrc',
            sizeBytes: 30,
            modifiedAt: DateTime(2026),
            source: SubtitleSource.library,
            workKey: 'RJ123456',
            matchKey: 'old-$i',
          ),
      ]);
      final state = await db.subtitles.state();
      final candidates = await db.subtitles.matchingCandidates(
        'RJ123456',
        'track_01.wav',
      );
      expect(candidates.length, 75);
      expect(candidates.every((e) => e.matchKey == 'track01'), isTrue);
      expect((await db.subtitles.state()).active, state.active);
      expect((await db.subtitles.stats()).count, 75);
      await db.subtitles.bind(candidates.first.path, 'BJ654321');
      expect(
        (await db.subtitles.matchingCandidates(
          'BJ654321',
          'track_01.wav',
        )).length,
        1,
      );
      expect(
        (await db.subtitles.matchingCandidates(
          'RJ123456',
          'track_01.wav',
        )).length,
        74,
      );
    },
  );
  test(
    'legacy rows migrate without changing files; work key folds zero padding',
    () async {
      await raw.insert('subtitle_entries', entry('old.lrc').toRow());
      final rows = await db.subtitles.query(workKey: 'RJ123456');
      expect(rows.single.name, 'old.lrc');
    },
  );
  test(
    'candidate is invisible, uncommitted generation never replaces current on reopen',
    () async {
      await db.subtitles.upsert([entry('old.lrc')]);
      final candidate = await db.subtitles.beginGeneration(root.path);
      await db.subtitles.stage(candidate.generation, [entry('new.lrc')]);
      expect((await db.subtitles.query()).single.name, 'old.lrc');
      await raw.close();
      raw = await databaseFactoryFfi.openDatabase('${root.path}/index.db');
      db = LocalLibraryDatabase.fromDatabase(raw);
      expect((await db.subtitles.query()).single.name, 'old.lrc');
      await db.subtitles.publish(
        candidate.generation,
        candidate.revision,
        root.path,
      );
      expect((await db.subtitles.query()).single.name, 'new.lrc');
    },
  );
  test(
    'new write invalidates a stale candidate without losing either old or newly imported assets',
    () async {
      await db.subtitles.upsert([entry('old.lrc')]);
      final candidate = await db.subtitles.beginGeneration(root.path);
      await db.subtitles.stage(candidate.generation, [entry('old.lrc')]);
      await db.subtitles.upsert([entry('new.lrc')]);
      await expectLater(
        db.subtitles.publish(
          candidate.generation,
          candidate.revision,
          root.path,
        ),
        throwsStateError,
      );
      expect((await db.subtitles.query()).length, 2);
    },
  );
  test('empty candidate or unavailable root keeps valid mappings', () async {
    await db.subtitles.upsert([entry('old.lrc')]);
    final c = await db.subtitles.beginGeneration(root.path);
    await expectLater(
      db.subtitles.publish(c.generation, c.revision, root.path),
      throwsStateError,
    );
    await expectLater(
      rebuildSubtitleIndex(db.subtitles, '${root.path}/not-mounted'),
      throwsStateError,
    );
    expect((await db.subtitles.query()).single.name, 'old.lrc');
  });
  test(
    'manual binding survives rebuilding and takes priority over path inference',
    () async {
      final file = File('${root.path}/RJ123456/track01.lrc');
      await file.create(recursive: true);
      await file.writeAsString('[00:00.00]ok');
      await db.subtitles.upsert([entry('track01.lrc', work: 'RJ123456')]);
      await db.subtitles.bind(file.path, 'BJ654321');
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect(
        (await db.subtitles.query(workKey: 'BJ654321')).single.path,
        file.path,
      );
      expect(await db.subtitles.query(workKey: 'RJ123456'), isEmpty);
    },
  );
  test(
    'folder aggregation counts descendants without materializing the whole library',
    () async {
      await db.subtitles.upsert([entry('a.lrc'), entry('b.srt')]);
      final folders = await db.subtitles.folders('');
      expect(folders.single.name, 'RJ0123456');
      expect(folders.single.count, 2);
    },
  );
  test(
    'manual ownership follows rename/move and rebuild does not re-infer the old work',
    () async {
      SharedPreferences.setMockInitialValues({
        lib.subtitleLibraryRootOverrideKey: root.path,
      });
      final file = File('${root.path}/RJ123456/track01.lrc');
      await file.create(recursive: true);
      await file.writeAsString('[00:00.00]bound');
      await rebuildSubtitleIndex(db.subtitles, root.path);
      await db.subtitles.bind(file.path, 'BJ654321');
      final original = (await db.subtitles.query(workKey: 'BJ654321')).single;
      final renamed = await lib.renameEntry(original, 'renamed', db: db);
      final moved = await lib.moveEntry(renamed, '已整理', db: db);
      await rebuildSubtitleIndex(db.subtitles, root.path);
      final bound = (await db.subtitles.query(workKey: 'BJ654321')).single;
      expect(bound.path, moved.path);
      expect(bound.name, 'renamed.lrc');
      expect(await db.subtitles.query(workKey: 'RJ123456'), isEmpty);
    },
  );
  test('cancelled rebuild keeps the complete active generation', () async {
    await db.subtitles.upsert([entry('old.lrc')]);
    for (var i = 0; i < 130; i++) {
      final file = File('${root.path}/RJ654321/$i.lrc');
      await file.create(recursive: true);
      await file.writeAsString('[00:00.00]candidate');
    }
    await expectLater(
      rebuildSubtitleIndex(db.subtitles, root.path, cancelled: () => true),
      throwsStateError,
    );
    expect((await db.subtitles.query()).single.name, 'old.lrc');
  });
}
