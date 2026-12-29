import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/playback_subtitles.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:kiko_local/src/services/subtitle_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const audio = [
    'MP3/Track1.案内.mp3',
    'MP3/Track2.休憩.mp3',
    'WAV/Track1.案内.wav',
    'WAV/Track2.休憩.wav',
  ];
  const captions = [
    'RJ123456/字幕/01.介绍.zh-CN.lrc',
    'RJ123456/字幕/02.休息.zh-CN.lrc',
  ];
  String? match(
    String path,
    List<String> subtitles, {
    List<String> tracks = audio,
  }) => matchSubtitlePath(
    path,
    subtitles,
    pathOf: (s) => s,
    audioPaths: tracks,
    allowNumberedAlignment: true,
  );
  SubtitleEntry entry(
    String name, {
    String? relative,
    String work = 'RJ123456',
  }) => SubtitleEntry(
    path: '/library/$work/$name',
    name: name,
    directory: work,
    sizeBytes: 30,
    modifiedAt: DateTime(2026),
    source: SubtitleSource.library,
    workKey: work,
    matchKey: 'legacy-key',
    relativePath: relative ?? '$work/$name',
  );

  test(
    'complete work sequence aligns translated titles and codec copies automatically',
    () {
      for (final path in audio) {
        expect(
          match(path, captions),
          captions[path.contains('Track1') ? 0 : 1],
        );
      }
      expect(
        matchSubtitlePath(
          audio.first,
          captions,
          pathOf: (s) => s,
          audioPaths: audio,
        ),
        isNull,
        reason: 'number alignment is library-only',
      );
      expect(
        match(audio.first, [...captions, 'RJ123456/字幕/01.介绍.zh-TW.lrc']),
        captions.first,
        reason: 'translation alternatives do not create a second track',
      );
    },
  );
  test(
    'partial, shifted, duplicate and different-disc sequences cannot guess',
    () {
      for (final bad in [
        [captions.first],
        ['RJ123456/01.介绍.lrc', 'RJ123456/03.休息.lrc'],
        [...captions, 'RJ123456/字幕/01.其他剪辑.lrc'],
        ['RJ123456/DiscA/01.介绍.lrc', 'RJ123456/DiscA/02.休息.lrc'],
      ]) {
        expect(match(audio.first, bad), isNull, reason: '$bad');
      }
      expect(match(audio.first, captions, tracks: [audio.first]), isNull);
      expect(
        match(
          'B/01.案内.wav',
          ['RJ123456/A/01.介绍.lrc', 'RJ123456/A/02.休息.lrc'],
          tracks: ['B/01.案内.wav', 'B/02.休憩.wav'],
        ),
        isNull,
      );
      expect(
        match(
          'A/01.案内.wav',
          captions,
          tracks: ['A/01.案内.wav', 'A/02.休憩.wav', 'B/01.案内.wav', 'B/02.休憩.wav'],
        ),
        isNull,
      );
      expect(
        match(
          '01.案内.en.wav',
          captions,
          tracks: ['01.案内.en.wav', '02.休憩.en.wav'],
        ),
        isNull,
      );
      expect(
        match(
          '01.案内.en.wav',
          ['RJ123456/01.Introduction.en.lrc', 'RJ123456/02.Rest.en.lrc'],
          tracks: ['01.案内.en.wav', '02.休憩.en.wav'],
        ),
        'RJ123456/01.Introduction.en.lrc',
      );
      expect(
        match(
          '01.案内.en.wav',
          ['RJ123456/01.Introduction.ja.lrc', 'RJ123456/02.Rest.ja.lrc'],
          tracks: ['01.案内.en.wav', '02.休憩.en.wav'],
        ),
        isNull,
      );
    },
  );
  test(
    'exact title beats numbered fallback; differing track numbers never fuzzy-match',
    () {
      expect(
        match(audio.first, [...captions, 'RJ123456/Track1.案内.lrc']),
        'RJ123456/Track1.案内.lrc',
      );
      expect(
        match(audio.first, ['RJ123456/11.介绍.lrc', 'RJ123456/12.休息.lrc']),
        isNull,
      );
    },
  );
  test(
    'provider and player repair old persisted indexes without opening subtitle tab or reimport',
    () async {
      SharedPreferences.setMockInitialValues({});
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      SubtitleLibraryProvider? provider;
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        final db = LocalLibraryDatabase.fromDatabase(raw);
        final hash = List.filled(64, 'a').join();
        await raw.insert(
          'subtitle_entries',
          entry(
            '${hash}_01.介绍.zh-CN.lrc',
            relative: 'collection/RJ0123456/版本/${hash}_01.介绍.zh-CN.lrc',
            work: 'RJ0123456',
          ).toRow(),
        );
        await raw.insert('subtitle_entries', entry('02.休息.zh-CN.lrc').toRow());
        provider = SubtitleLibraryProvider(
          dbProvider: () => db,
          collectSidecarNodes: () async => [],
        );
        final repaired = await provider.entriesForWork('RJ123456');
        expect(repaired.length, 2);
        expect(repaired.any((e) => e.name == '01.介绍.zh-CN.lrc'), isTrue);
        final before = await db.subtitles.state();
        final held = Completer<void>();
        final importQueue = db.subtitles.serialized(() => held.future);
        try {
          await db.subtitles.upgradeMatchingIndex().timeout(
            const Duration(seconds: 1),
          );
        } finally {
          held.complete();
          await importQueue;
        }
        final result = await loadPlaybackSubtitle(
          const AudioTrack(
            id: 'old-session',
            title: 'Track1.案内',
            originalFileName: 'Track1.案内.mp3',
            relativePath: 'MP3/Track1.案内.mp3',
            rjCode: 'RJ123456',
            source: 'https://test.invalid/audio',
          ),
          entries: await provider.candidates('RJ123456', 'Track1.案内.mp3'),
          audioRelativePaths: audio,
          readLocal: (path) async => utf8.encode('[00:00.00]自动恢复成功:$path'),
        );
        expect(result.source.isNone, isFalse);
        expect(result.lyrics!.lines.first.text, contains('01.介绍.zh-CN.lrc'));
        expect((await db.subtitles.stats()).count, 2);
        await db.subtitles.upgradeMatchingIndex();
        expect(
          (await db.subtitles.state()).revision,
          before.revision,
          reason: 'completed upgrade is O(1)',
        );
      } finally {
        provider?.dispose();
        await raw.close();
      }
    },
  );
  test(
    'persistent repair resumes committed pages after interruption and preserves manual ownership',
    () async {
      final root = await Directory.systemTemp.createTemp('overlay-resume-');
      var raw = await databaseFactoryFfi.openDatabase('${root.path}/old.db');
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        var db = LocalLibraryDatabase.fromDatabase(raw);
        await db.subtitles.upsert([
          for (var i = 0; i < 300; i++) entry('Track$i.lrc'),
        ]);
        final boundPath = '/library/RJ123456/Track0.lrc';
        await db.subtitles.bind(boundPath, 'BJ654321');
        var interrupted = false;
        await expectLater(
          db.subtitles.upgradeMatchingIndex(
            onProgress: (count) {
              if (count >= 128 && !interrupted) {
                interrupted = true;
                throw StateError('synthetic kill');
              }
            },
          ),
          throwsStateError,
        );
        final progress = (await raw.query('subtitle_index_state')).single;
        expect(progress['matching_after'], isNotEmpty);
        expect(progress['matching_version'], 0);
        await raw.close();
        raw = await databaseFactoryFfi.openDatabase('${root.path}/old.db');
        db = LocalLibraryDatabase.fromDatabase(raw);
        var resumed = 0;
        await db.subtitles.upgradeMatchingIndex(onProgress: (n) => resumed = n);
        expect(resumed, 172);
        expect((await db.subtitles.stats()).count, 300);
        expect(
          (await db.subtitles.query(workKey: 'BJ654321')).single.path,
          boundPath,
        );
        expect(
          (await raw.query('subtitle_index_state')).single['matching_version'],
          subtitleMatchingVersion,
        );
      } finally {
        await raw.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    '100000 legacy rows upgrade in bounded pages and all 5000 work sequences align',
    () async {
      final root = await Directory.systemTemp.createTemp('overlay-100k-');
      final raw = await databaseFactoryFfi.openDatabase('${root.path}/old.db');
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        final db = LocalLibraryDatabase.fromDatabase(raw);
        await db.subtitles.ensure();
        for (var work = 0; work < 5000; work += 25) {
          final batch = raw.batch();
          for (var w = work; w < work + 25; w++) {
            for (var track = 1; track <= 20; track++) {
              final code = 'RJ${1000000 + w}';
              final e = entry(
                '${track.toString().padLeft(2, '0')}.中文标题.lrc',
                work: code,
              );
              batch.insert('subtitle_index', {
                'generation': 0,
                ...e.toRow(),
                'original_name': e.name,
              });
              batch.insert('subtitle_entries', e.toRow());
            }
          }
          await batch.commit(noResult: true);
        }
        final memory = ProcessInfo.currentRss;
        final timer = Stopwatch()..start();
        var pages = 0, processed = 0;
        await db.subtitles.upgradeMatchingIndex(
          onProgress: (n) {
            expect(n - processed, lessThanOrEqualTo(128));
            processed = n;
            pages++;
          },
        );
        final upgradeMs = timer.elapsedMilliseconds;
        expect(processed, 100000);
        expect((await db.subtitles.stats()).count, 100000);
        final trackPaths = [
          for (var i = 1; i <= 20; i++) 'WAV/Track$i.日本語.wav',
        ];
        var matched = 0;
        timer.reset();
        for (var w = 0; w < 5000; w++) {
          final entries = await db.subtitles.matchingCandidates(
            'RJ${1000000 + w}',
            trackPaths.first,
            includeNumberedAlignment: true,
          );
          expect(entries.length, 20);
          for (final path in trackPaths) {
            if (matchSubtitlePath(
                  path,
                  entries,
                  pathOf: (e) => e.relativePath,
                  nameOf: (e) => e.matchingName,
                  audioPaths: trackPaths,
                  allowNumberedAlignment: true,
                ) !=
                null)
              matched++;
          }
        }
        expect(matched, 100000);
        final report = {
          'scope':
              'Production index upgrade/query/matcher on desktop SQLite FFI; synthetic bilingual titles',
          'old_rows': 100000,
          'works': 5000,
          'post_upgrade_rows': (await db.subtitles.stats()).count,
          'matched_tracks': matched,
          'upgrade_ms': upgradeMs,
          'alignment_ms': timer.elapsedMilliseconds,
          'pages': pages,
          'max_page_rows': 128,
          'rss_before_upgrade': memory,
          'rss_after_alignment': ProcessInfo.currentRss,
          'process_max_rss': ProcessInfo.maxRss,
        };
        final output = Platform.environment['RLPLAYER_OVERLAY_SCALE_REPORT'];
        if (output != null)
          await File(output).writeAsString(
            '${const JsonEncoder.withIndent('  ').convert(report)}\n',
          );
        print(jsonEncode(report));
      } finally {
        await raw.close();
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
