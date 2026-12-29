import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/online_file_paths.dart';
import 'package:kiko_local/src/services/online_playback.dart';
import 'package:kiko_local/src/services/playback_subtitles.dart';
import 'package:kiko_local/src/services/subtitle_importer.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'import -> existing index -> all codec copies -> actual playback, preserving edits',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'rl-codec-regression-',
      );
      final raw = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
      final api = KikoeruApiService()..init('https://fixture.invalid');
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        final db = LocalLibraryDatabase.fromDatabase(raw);
        // Real public tree names only; no audio or third-party lyrics are bundled.
        final fixture =
            jsonDecode(
                  File(
                    'test/fixtures/rj1714903_track_names.json',
                  ).readAsStringSync(),
                )
                as Map;
        final tree = (fixture['tree'] as List)
            .map(
              (e) =>
                  OnlineFileNode.fromJson(Map<String, dynamic>.from(e as Map)),
            )
            .toList();
        final paths = onlineFilePaths(tree);
        final audioPaths = paths.entries
            .where((e) => e.key.isAudio)
            .map((e) => e.value)
            .toList();
        expect(audioPaths.length, 19);
        // Seven synthetic timelines, named using the screenshot's convention.
        final archive = Archive();
        final expected = <String, String>{};
        for (final path in audioPaths.where(
          (s) => s.startsWith('WAV/') || s.startsWith('特典/'),
        )) {
          final stem = stripAudioExtension(path.split('/').last).trim();
          expected[audioMatchKey('$stem.wav')] = 'test timeline ${expected.length + 1}';
          archive.add(
            ArchiveFile.bytes(
              'RJ01714903/$stem.lrc',
              utf8.encode('[00:00.00]${expected[audioMatchKey('$stem.wav')]}'),
            ),
          );
        }
        final zip = File('${root.path}/captions.zip')
          ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
        final imported = await SubtitleImporter(
          db.subtitles,
        ).run([zip.path], '${root.path}/library');
        expect(imported.imported, 7);
        expect(imported.errors, 0);
        final before = await db.subtitles.state();
        final entries = await db.subtitles.query(workKey: 'RJ1714903');
        var matched = 0, loaded = 0;
        for (final path in audioPaths) {
          final caption = matchSubtitlePath(
            path,
            entries,
            pathOf: (e) => e.relativePath,
            nameOf: (e) => e.matchingName,
            audioPaths: audioPaths,
          );
          // 1.13.1：SEなし版与其它格式版共享同一份歌词。
          const shouldMatch = true;
          expect(caption != null, shouldMatch, reason: path);
          if (caption != null) matched++;
          final candidates = await db.subtitles.matchingCandidates(
            'RJ01714903',
            path.split('/').last,
          );
          final result = await loadPlaybackSubtitle(
            AudioTrack(
              id: path,
              title: path,
              source: 'https://fixture.invalid/audio',
              originalFileName: path.split('/').last,
              relativePath: path,
              rjCode: 'RJ01714903',
            ),
            entries: candidates,
            audioRelativePaths: audioPaths,
          );
          expect(!result.source.isNone, shouldMatch, reason: path);
          if (result.lyrics != null) {
            loaded++;
            expect(result.source.origin, SubtitleOrigin.library);
            expect(
              result.lyrics!.lines.first.text,
              expected[audioMatchKey(path.split('/').last)],
            );
          }
        }
        // 19 个音轨（mp3/WAV/SEなし/特典）全部命中同一套 7 份歌词。
        expect(matched, 19);
        expect(loaded, 19);
        expect((await db.subtitles.state()).active, before.active);
        expect((await db.subtitles.stats()).count, 7);

        // Server captions use the identical path decision too.
        final shared = [
          const OnlineFileNode(
            type: 'folder',
            title: 'mp3',
            children: [
              OnlineFileNode(
                type: 'audio',
                title: '01.mp3',
                mediaStreamUrl: 'https://fixture.invalid/mp3',
              ),
            ],
          ),
          const OnlineFileNode(
            type: 'folder',
            title: 'WAV',
            children: [
              OnlineFileNode(
                type: 'audio',
                title: '01.wav',
                mediaStreamUrl: 'https://fixture.invalid/wav',
              ),
            ],
          ),
          const OnlineFileNode(
            type: 'text',
            title: '01.lrc',
            mediaStreamUrl: 'https://fixture.invalid/caption',
          ),
        ];
        final tracks = await onlinePlaybackTracks(
          work: const OnlineWork(id: 123456, title: 'fixture'),
          tree: shared,
          api: api,
        );
        expect(
          tracks.map((t) => t.subtitleUrl),
          everyElement('https://fixture.invalid/caption'),
        );
      } finally {
        api.close();
        await raw.close();
        await root.delete(recursive: true);
      }
    },
  );
}
