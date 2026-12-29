import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_importer.dart';
import 'package:kiko_local/src/services/subtitle_reindexer.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

List<int> zip(Map<String, List<int>> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.add(ArchiveFile.bytes(e.key, e.value));
  }
  return ZipEncoder().encodeBytes(a);
}

void main() {
  sqfliteFfiInit();
  late Directory root, inbox;
  late Database raw;
  late LocalLibraryDatabase db;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('sublib-import-');
    inbox = await Directory.systemTemp.createTemp('sub-inbox-');
    raw = await databaseFactoryFfi.openDatabase('${inbox.path}/db.sqlite');
    await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
    db = LocalLibraryDatabase.fromDatabase(raw);
  });
  tearDown(() async {
    await raw.close();
    await root.delete(recursive: true);
    await inbox.delete(recursive: true);
  });
  Future<String> seed(String name, List<int> bytes) async {
    final f = File('${inbox.path}/$name');
    await f.writeAsBytes(bytes);
    return f.path;
  }

  test(
    'nested multi-work zip -> canonical work-scoped index, replay is idempotent',
    () async {
      final pack = await seed(
        'collection.zip',
        zip({
          'RJ0123456.zip': zip({
            'track01.mp3.lrc': utf8.encode('[00:00.00]作品A'),
          }),
          'RJ654321.zip': zip({
            'track01.srt': utf8.encode(
              '1\n00:00:00,000 --> 00:00:02,000\n作品B\n',
            ),
          }),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      final first = await importer.run([pack], root.path);
      expect(first.imported, 2);
      expect(first.nested, 2);
      expect(first.errors, 0);
      final a = await db.subtitles.query(workKey: 'RJ123456');
      final b = await db.subtitles.query(workKey: 'RJ654321');
      expect(a.single.matchKey, 'track01');
      expect(b.single.matchKey, 'track01');
      expect(await File(a.single.path).readAsString(), contains('作品A'));
      final again = await importer.run([pack], root.path);
      expect(again.imported, 0);
      expect(again.duplicates, 2);
      expect((await db.subtitles.stats()).count, 2);
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect((await db.subtitles.stats()).count, 2);
    },
  );
  test(
    'long CJK and Windows-hostile names import without poisoning later captions',
    () async {
      final names = [
        '${'長い字幕名' * 70}.lrc',
        '${'あ' * 90}.wav.lrc',
        'トラック３：営業前、げん担ぎの音声（SEなし）.lrc',
        'track:03?.lrc',
        'normal.lrc',
      ];
      final path = await seed(
        'RJ123456-long.zip',
        zip({
          for (final name in names)
            name: utf8.encode('[00:00.00]fixture $name'),
        }),
      );
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path);
      expect(result.errors, 0);
      expect(result.imported, names.length);
      final entries = await db.subtitles.query();
      expect(entries.map((e) => e.name).toSet(), names.toSet());
      expect(
        entries.every((e) => utf8.encode(e.path.split('/').last).length <= 200),
        isTrue,
      );
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect(
        (await db.subtitles.query()).map((e) => e.name).toSet(),
        names.toSet(),
      );
    },
  );
  test(
    'partial import retries only failed archive entries without re-extracting successes',
    () async {
      final path = await seed(
        'RJ123456-partial.zip',
        zip({
          for (var i = 0; i < 600; i++)
            'track$i.lrc': utf8.encode('[00:00.00]$i'),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([path], root.path);
      final job = (await db.subtitles.jobs()).single;
      final first = (await db.subtitles.query()).first;
      await File(first.path).delete();
      await db.subtitles.remove([first.path]);
      await db.subtitles.updateJob(job['id'] as String, {
        'state': 'partial',
        'checkpoint': null,
        'errors': 0,
      });
      final repaired = await importer.run([path], root.path);
      expect(repaired.decompressed, 1);
      expect(repaired.errors, 0);
      expect((await db.subtitles.stats()).count, 600);
    },
  );
  test(
    'old prepared long-name batch migrates paths then recovers atomically',
    () async {
      final name = '${'超長ファイル' * 30}.lrc';
      final bytes = utf8.encode('[00:00.00]long');
      final path = await seed(
        'RJ123456-oldprepared.zip',
        zip({name: bytes, 'normal.lrc': utf8.encode('[00:00.00]normal')}),
      );
      final staging = Directory('${root.path}/.rlplayer/jobs/old')
        ..createSync(recursive: true);
      final hash = sha256.convert(bytes).toString();
      final part = File('${staging.path}/prepared.part')
        ..writeAsBytesSync(bytes);
      await db.subtitles.putJob({
        'id': 'old',
        'kind': 'import',
        'root': root.path,
        'sources': jsonEncode([path]),
        'state': 'interrupted',
        'updated_at': 1,
      });
      await db.subtitles.prepareBatch('old', [
        {
          'key': 'old-key',
          'existing': false,
          'part': part.path,
          'cursor': {
            'source': 0,
            'stack': [0],
          },
          'row': {
            'path': '${root.path}/RJ123456/版本/$hash/$name',
            'name': name,
            'original_name': name,
            'directory': 'RJ123456',
            'relative_path': 'RJ123456/$name',
            'size_bytes': bytes.length,
            'modified_at': 1,
            'source': 'library',
            'work_key': 'RJ123456',
            'match_key': 'long',
            'extension': '.lrc',
            'content_hash': hash,
            'library_root': root.path,
          },
        },
      ]);
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path, resumeId: 'old');
      expect(result.errors, 0);
      expect((await db.subtitles.stats()).count, 2);
      expect((await db.subtitles.query()).map((e) => e.name), contains(name));
      expect(
        (await raw.query(
          'subtitle_job_items',
        )).where((r) => r['state'] == 'prepared'),
        isEmpty,
      );
    },
  );
  test(
    'commit IO failure interrupts once instead of poisoning every later caption',
    () async {
      final path = await seed(
        'RJ123456-blocked.zip',
        zip({
          for (var i = 0; i < 600; i++)
            'track$i.lrc': utf8.encode('[00:00.00]$i'),
        }),
      );
      File(
        '${root.path}/RJ123456',
      ).writeAsStringSync('blocks output directory');
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path);
      expect(result.state, 'interrupted');
      expect(result.errors, lessThan(3));
      expect(result.decompressed, lessThanOrEqualTo(512));
      expect((await db.subtitles.stats()).count, 0);
    },
  );
  test(
    'isolated CRC failure is logged and retry skips every successfully imported entry',
    () async {
      final path = await seed(
        'RJ123456-crc.zip',
        zip({
          for (var i = 0; i < 300; i++) '$i.lrc': utf8.encode('[00:00.00]$i'),
        }),
      );
      final bytes = File(path).readAsBytesSync();
      for (var i = 0; i < bytes.length - 46; i++) {
        if (bytes[i] == 0x50 &&
            bytes[i + 1] == 0x4b &&
            bytes[i + 2] == 1 &&
            bytes[i + 3] == 2) {
          bytes[i + 16] ^= 255;
          break;
        }
      }
      File(path).writeAsBytesSync(bytes);
      final importer = SubtitleImporter(db.subtitles);
      final first = await importer.run([path], root.path);
      expect(first.errors, 1);
      expect(first.imported, 299);
      final retried = await importer.run([path], root.path);
      expect(retried.errors, 1);
      expect(retried.decompressed, 1);
      expect((await db.subtitles.stats()).count, 299);
    },
  );
  test(
    'prepared packed batch repairs an interrupted partial destination and preserves source bytes',
    () async {
      final bytes = utf8.encode('[00:00.00]packed recovery');
      final path = await seed('RJ123456-packed.zip', zip({'01.lrc': bytes}));
      final hash = sha256.convert(bytes).toString();
      final staging = Directory('${root.path}/.rlplayer/jobs/packed')
        ..createSync(recursive: true);
      final pack = File('${staging.path}/batch.part')
        ..writeAsBytesSync([9, 8, 7, ...bytes]);
      final target = File('${root.path}/RJ123456/版本/${hash}_01.lrc')
        ..createSync(recursive: true);
      target.writeAsStringSync('truncated');
      await db.subtitles.putJob({
        'id': 'packed',
        'kind': 'import',
        'root': root.path,
        'sources': jsonEncode([path]),
        'state': 'interrupted',
        'updated_at': 1,
        'import_version': 2,
      });
      await db.subtitles.prepareBatch('packed', [
        {
          'key': 'key',
          'existing': false,
          'part': pack.path,
          'packed_offset': 3,
          'packed_size': bytes.length,
          'cursor': {
            'source': 0,
            'stack': [0],
          },
          'row': {
            'path': target.path,
            'name': '01.lrc',
            'original_name': '01.lrc',
            'directory': 'RJ123456',
            'relative_path': 'RJ123456/01.lrc',
            'size_bytes': bytes.length,
            'modified_at': 1,
            'source': 'library',
            'work_key': 'RJ123456',
            'match_key': '01',
            'extension': '.lrc',
            'content_hash': hash,
            'library_root': root.path,
          },
        },
      ]);
      final done = await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path, resumeId: 'packed');
      expect(done.errors, 0);
      expect((await db.subtitles.stats()).count, 1);
      expect(await target.readAsBytes(), bytes);
    },
  );
  test(
    'duplicate names preserve original disc directory through rebuild',
    () async {
      final pack = await seed(
        'RJ0123456.zip',
        zip({
          'A/01.m4a.lrc': utf8.encode('[00:00.00]A'),
          'B/01.m4a.lrc': utf8.encode('[00:00.00]B'),
        }),
      );
      await SubtitleImporter(db.subtitles).run([pack], root.path);
      expect((await db.subtitles.query()).map((e) => e.relativePath).toSet(), {
        'RJ123456/A/01.m4a.lrc',
        'RJ123456/B/01.m4a.lrc',
      });
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect((await db.subtitles.query()).map((e) => e.relativePath).toSet(), {
        'RJ123456/A/01.m4a.lrc',
        'RJ123456/B/01.m4a.lrc',
      });
    },
  );
  test(
    'identical names/content in separate discs survive a cold index rebuild',
    () async {
      final pack = await seed(
        'RJ0123456.zip',
        zip({
          'DiscA/01.lrc': utf8.encode('[00:00.00]same text'),
          'DiscB/01.lrc': utf8.encode('[00:00.00]same text'),
        }),
      );
      final imported = await SubtitleImporter(
        db.subtitles,
      ).run([pack], root.path);
      expect(imported.imported, 2);
      final before = await db.subtitles.query();
      expect(before.map((e) => e.path).toSet().length, 2);
      await raw.close();
      raw = await databaseFactoryFfi.openDatabase('${inbox.path}/fresh.sqlite');
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      db = LocalLibraryDatabase.fromDatabase(raw);
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect((await db.subtitles.query()).map((e) => e.relativePath).toSet(), {
        'RJ123456/DiscA/01.lrc',
        'RJ123456/DiscB/01.lrc',
      });
    },
  );
  test(
    'bad inner archive and traversal are isolated, known good mappings stay',
    () async {
      final pack = await seed(
        'mixed.zip',
        zip({
          'RJ123456.zip': zip({
            '../../escape.lrc': utf8.encode('[00:00.00]bad'),
            'track01.lrc': utf8.encode('[00:00.00]good'),
          }),
          'broken.zip': [1, 2, 3],
        }),
      );
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([pack], root.path);
      expect(result.imported, 1);
      expect(result.rejected, greaterThan(0));
      expect(result.errors, 1);
      expect((await db.subtitles.stats()).count, 1);
      expect(File('${root.parent.path}/escape.lrc').existsSync(), isFalse);
    },
  );
  test(
    'reselecting a v2 completed ZIP replays directory associations once then becomes fast again',
    () async {
      final pack = await seed(
        'RJ123456-upgrade.zip',
        zip({
          'DiscA/01.lrc': utf8.encode('[00:00.00]A'),
          'DiscB/01.lrc': utf8.encode('[00:00.00]B'),
          '02.lrc': utf8.encode('[00:00.00]root'),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([pack], root.path);
      final job = (await db.subtitles.jobs()).single;
      await db.subtitles.updateJob(job['id'] as String, {'import_version': 2});
      // Simulate the v2 receipt namespace; v3 receipts did not exist yet.
      await raw.delete('subtitle_archive_receipts');
      final upgraded = await importer.run([pack], root.path);
      expect(upgraded.decompressed, 2);
      expect((await db.subtitles.query()).map((e) => e.relativePath).toSet(), {
        'RJ123456/DiscA/01.lrc',
        'RJ123456/DiscB/01.lrc',
        'RJ123456/02.lrc',
      });
      expect((await importer.run([pack], root.path)).decompressed, 0);
    },
  );
  test(
    'startup restores unchanged old ZIP directory associations without reselecting files',
    () async {
      final pack = await seed(
        'RJ123456-overlay.zip',
        zip({
          'DiscA/01.lrc': utf8.encode('[00:00.00]A'),
          'DiscB/01.lrc': utf8.encode('[00:00.00]B'),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([pack], root.path);
      final job = (await db.subtitles.jobs()).single;
      final before = await db.subtitles.query();
      await db.subtitles.remove([before.last.path]);
      await raw.delete('subtitle_archive_receipts');
      await db.subtitles.updateJob(job['id'] as String, {'import_version': 2});
      expect(await importer.recoverLegacyImports(root.path), 1);
      expect((await db.subtitles.query()).map((e) => e.relativePath).toSet(), {
        'RJ123456/DiscA/01.lrc',
        'RJ123456/DiscB/01.lrc',
      });
      expect(await importer.recoverLegacyImports(root.path), 0);
      expect((await db.subtitles.jobs()).single['import_version'], 3);
    },
  );
  test(
    'automatic legacy recovery leaves missing or replaced source receipts untouched',
    () async {
      final pack = await seed(
        'RJ123456-changed.zip',
        zip({'DiscA/01.lrc': utf8.encode('[00:00.00]old')}),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([pack], root.path);
      final job = (await db.subtitles.jobs()).single;
      await db.subtitles.updateJob(job['id'] as String, {'import_version': 2});
      await File(
        pack,
      ).writeAsBytes(zip({'DiscB/02.lrc': utf8.encode('[00:00.00]new')}));
      expect(await importer.recoverLegacyImports(root.path), 0);
      await File(pack).delete();
      expect(await importer.recoverLegacyImports(root.path), 0);
      expect((await db.subtitles.jobs()).single['import_version'], 2);
      expect((await db.subtitles.jobs()).single['state'], 'completed');
      expect(
        (await db.subtitles.query()).single.relativePath,
        'RJ123456/DiscA/01.lrc',
      );
    },
  );
  test(
    'automatic ZIP recovery retries after a process interruption without user selection',
    () async {
      final pack = await seed(
        'RJ123456-auto-resume.zip',
        zip({
          for (var i = 0; i < 140; i++)
            'DiscA/$i.lrc': utf8.encode('[00:00.00]resume $i'),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([pack], root.path);
      final job = (await db.subtitles.jobs()).single;
      await db.subtitles.updateJob(job['id'] as String, {
        'import_version': 3,
        'state': 'running',
        'alignment_recovery': 1,
      });
      expect(await importer.recoverLegacyImports(root.path), 1);
      final completed = (await db.subtitles.jobs()).single;
      expect(completed['alignment_recovery'], 0);
      expect(completed['state'], 'completed');
      expect((await db.subtitles.stats()).count, 140);
    },
  );
  test(
    'non-timecoded txt is ignored; real timecoded txt becomes playable LRC',
    () async {
      final pack = await seed(
        'RJ123456.zip',
        zip({
          'readme.txt': utf8.encode('说明'),
          'track01.txt': utf8.encode('[00:00.00]歌词'),
        }),
      );
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([pack], root.path);
      expect(result.imported, 1);
      expect((await db.subtitles.query()).single.name, 'track01.lrc');
    },
  );
  test(
    'reselecting a paused ZIP automatically resumes without replaying committed captions',
    () async {
      final path = await seed(
        'RJ123456-resume.zip',
        zip({
          for (var i = 0; i < 1000; i++)
            'track$i.lrc': utf8.encode('[00:00.00]line $i'),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      final first = await importer.run(
        [path],
        root.path,
        onProgress: (p) {
          if (p.imported >= 128) importer.cancel();
        },
      );
      final before = (await db.subtitles.stats()).count;
      final again = await importer.run([path], root.path);
      expect(again.imported, 1000);
      expect(again.duplicates, 0);
      expect(again.decompressed, 1000 - before);
      expect(first.state, isIn(['paused', 'completed']));
      final repeat = await importer.run([path], root.path);
      expect(repeat.decompressed, 0);
      expect(repeat.duplicates, 1000);
      expect((await db.subtitles.jobs()).length, 1);
    },
  );
  test(
    'upgrading an old job identity keeps its committed task and enables fast original-ZIP replay',
    () async {
      final path = await seed(
        'RJ123456-legacy.zip',
        zip({'01.lrc': utf8.encode('[00:00.00]ok')}),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([path], root.path);
      final job = (await db.subtitles.jobs()).single;
      final digest = sha256.convert(File(path).readAsBytesSync()).toString();
      await db.subtitles.updateJob(job['id'] as String, {
        'source_identity': jsonEncode([
          {'path': path, 'bytes': File(path).lengthSync(), 'sha256': digest},
        ]),
      });
      final again = await importer.run([path], root.path);
      expect(again.duplicates, 1);
      expect(again.decompressed, 0);
      expect((await db.subtitles.jobs()).length, 1);
    },
  );
  test(
    'directory reimport detects newly added files rather than skipping an unchanged root name',
    () async {
      final folder = Directory('${inbox.path}/RJ123456')..createSync();
      File('${folder.path}/first.lrc').writeAsStringSync('[00:00.00]first');
      await SubtitleImporter(db.subtitles).run([folder.path], root.path);
      File('${folder.path}/second.lrc').writeAsStringSync('[00:00.00]second');
      await SubtitleImporter(db.subtitles).run([folder.path], root.path);
      expect((await db.subtitles.stats()).count, 2);
    },
  );
  test(
    'different-content subtitle versions retain original filenames and files',
    () async {
      final a = await seed(
        'RJ123456-a.zip',
        zip({'track01.lrc': utf8.encode('[00:00.00]旧版')}),
      );
      final b = await seed(
        'RJ123456-b.zip',
        zip({'track01.lrc': utf8.encode('[00:00.00]新版')}),
      );
      await SubtitleImporter(db.subtitles).run([a, b], root.path);
      final rows = await db.subtitles.query(workKey: 'RJ123456');
      expect(rows.length, 2);
      expect(rows.every((e) => e.name == 'track01.lrc'), isTrue);
      expect(rows.map((e) => e.contentHash).toSet().length, 2);
    },
  );
  test(
    'pause after bounded commit and resume retains completed units without duplicates',
    () async {
      final files = <String, List<int>>{};
      for (var i = 0; i < 96; i++) {
        files['RJ123456/track$i.lrc'] = utf8.encode('[00:00.00]line $i');
      }
      final path = await seed('pause.zip', zip(files));
      final importer = SubtitleImporter(db.subtitles);
      var requested = false;
      final result = await importer.run(
        [path],
        root.path,
        onProgress: (_) {
          if (!requested) {
            requested = true;
            importer.cancel();
          }
        },
      );
      final jobs = await db.subtitles.jobs();
      final before = await db.subtitles.stats();
      expect(before.count, greaterThan(0));
      final resumed = await importer.run(
        [path],
        root.path,
        resumeId: jobs.first['id'] as String,
      );
      expect((await db.subtitles.stats()).count, 96);
      expect(resumed.errors, 0);
      expect(result.state, isIn(['paused', 'completed']));
      expect(resumed.imported, 96);
      expect(resumed.duplicates, 0);
      final saved = (await db.subtitles.jobs()).first;
      expect(saved['imported'], 96);
    },
  );
  test(
    'prepared rename without DB mapping is recovered before replay',
    () async {
      final path = await seed(
        'RJ123456.zip',
        zip({'track01.lrc': utf8.encode('[00:00.00]recover')}),
      );
      await SubtitleImporter(db.subtitles).run([path], root.path);
      final job = (await db.subtitles.jobs()).first;
      final item = (await raw.query('subtitle_job_items')).first;
      await raw.update(
        'subtitle_job_items',
        {'state': 'prepared'},
        where: 'job_id=?',
        whereArgs: [job['id']],
      );
      final entry = (await db.subtitles.query()).single;
      await db.subtitles.remove([entry.path]);
      expect(await db.subtitles.query(), isEmpty);
      await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path, resumeId: job['id'] as String);
      expect((await db.subtitles.query()).single.path, entry.path);
      expect(
        (await raw.query(
          'subtitle_job_items',
          where: 'item_key=?',
          whereArgs: [item['item_key']],
        )).single['state'],
        'committed',
      );
    },
  );
  test(
    'identical subtitle bytes with different filenames do not share staging files',
    () async {
      final path = await seed(
        'RJ123456.zip',
        zip({
          'track01.lrc': utf8.encode('[00:00.00]same'),
          'track02.lrc': utf8.encode('[00:00.00]same'),
        }),
      );
      final result = await SubtitleImporter(
        db.subtitles,
      ).run([path], root.path);
      expect(result.imported, 2);
      expect(result.errors, 0);
      final entries = await db.subtitles.query(workKey: 'RJ123456');
      expect(entries.length, 2);
      expect(entries.every((e) => File(e.path).existsSync()), isTrue);
      expect(entries.every((e) => e.directory == 'RJ123456'), isTrue);
      await rebuildSubtitleIndex(db.subtitles, root.path);
      expect((await db.subtitles.query(folder: 'RJ123456')).length, 2);
    },
  );
  test(
    'resume rejects changed source without losing committed mappings',
    () async {
      final path = await seed(
        'RJ123456.zip',
        zip({'track01.lrc': utf8.encode('[00:00.00]before')}),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run([path], root.path);
      final job = (await db.subtitles.jobs()).first;
      await File(
        path,
      ).writeAsBytes(zip({'track02.lrc': utf8.encode('[00:00.00]changed')}));
      await expectLater(
        importer.run([path], root.path, resumeId: job['id'] as String),
        throwsStateError,
      );
      expect((await db.subtitles.query()).single.name, 'track01.lrc');
    },
  );

  test(
    'nested pause cursor resumes within its work zip without replaying completed payloads',
    () async {
      final inner = <String, List<int>>{};
      for (var i = 0; i < 96; i++) {
        inner['track$i.lrc'] = utf8.encode('[00:00.00]nested $i');
      }
      final path = await seed(
        'many.zip',
        zip({
          'RJ123456.zip': zip(inner),
          'RJ654321.zip': zip({'other.lrc': utf8.encode('[00:00.00]other')}),
        }),
      );
      final importer = SubtitleImporter(db.subtitles);
      await importer.run(
        [path],
        root.path,
        onProgress: (p) {
          if (p.imported >= 32) importer.cancel();
        },
      );
      final job = (await db.subtitles.jobs()).first;
      final done = await importer.run(
        [path],
        root.path,
        resumeId: job['id'] as String,
      );
      expect((await db.subtitles.stats()).count, 97);
      expect(done.imported, 97);
      expect(done.duplicates, 0);
    },
  );
  test(
    'folder containing several ZIPs resumes safely without applying one ZIP cursor to another',
    () async {
      for (var part = 0; part < 3; part++) {
        final inner = <String, List<int>>{};
        for (var i = 0; i < 48; i++) {
          inner['track$i.lrc'] = utf8.encode('[00:00.00]folder $part $i');
        }
        await seed('RJ${700000 + part}.zip', zip(inner));
      }
      final importer = SubtitleImporter(db.subtitles);
      await importer.run(
        [inbox.path],
        root.path,
        onProgress: (p) {
          if (p.imported >= 32) importer.cancel();
        },
      );
      final job = (await db.subtitles.jobs()).first;
      final resumed = await importer.run(
        [inbox.path],
        root.path,
        resumeId: job['id'] as String,
      );
      expect((await db.subtitles.stats()).count, 144);
      expect(resumed.imported, 144);
      expect(resumed.errors, 0);
    },
  );
}
