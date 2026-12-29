import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/local_caption_links.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';
import 'package:kiko_local/src/services/online_file_paths.dart';
import 'package:kiko_local/src/services/online_playback.dart';
import 'package:kiko_local/src/services/playback_subtitles.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';
import 'package:kiko_local/src/services/scan_rules.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const fixtureWork = OnlineWork(
  id: 123456,
  sourceId: 'RJ123456',
  title: '合成匹配测试',
);
OnlineFileNode node(
  String title, {
  bool audio = false,
  String? url,
  String? hash,
}) => OnlineFileNode(
  type: audio ? 'audio' : 'text',
  title: title,
  hash: hash,
  mediaStreamUrl:
      url ?? 'https://fixture.invalid/${Uri.encodeComponent(title)}',
);
SubtitleEntry entry(String name, {String path = '字幕/01.lrc'}) => SubtitleEntry(
  path: '/library/$name',
  name: name,
  directory: 'RJ123456',
  relativePath: 'RJ123456/$path',
  sizeBytes: 20,
  modifiedAt: DateTime(2026),
  source: SubtitleSource.library,
  workKey: 'RJ123456',
  matchKey: 'old-key',
);

void main() {
  sqfliteFfiInit();
  test(
    'UTF16 simplified/traditional timelines decode with BOM before matching is declared failed',
    () async {
      for (final text in ['[00:00.00]简体歌词', '[00:00.00]繁體歌詞']) {
        for (final little in [true, false]) {
          final bytes = <int>[
            if (little) ...[0xff, 0xfe] else ...[0xfe, 0xff],
            for (final unit in text.codeUnits)
              ...(little ? [unit & 255, unit >> 8] : [unit >> 8, unit & 255]),
          ];
          expect(decodeTextWithFallback(bytes), text);
          final result = await loadPlaybackSubtitle(
            const AudioTrack(
              id: 'u16',
              title: '01',
              source: 'https://audio.invalid',
              originalFileName: '01.wav',
            ),
            entries: [entry('01.lrc')],
            readLocal: (_) async => bytes,
          );
          expect(result.lyrics!.lines.single.text, text.split(']').last);
        }
      }
    },
  );
  test(
    'punctuation aliases share index keys without fuzzy track-number or version guesses',
    () {
      expect(
        subtitleMatchRank('Track01：案内♡.wav', 'Track01_案内.lrc'),
        greaterThan(0),
      );
      expect(
        audioMatchKey('Track01：案内♡.wav'),
        subtitleMatchKey('Track01_案内.lrc'),
      );
      for (final pair in [
        ('Track01：案内.wav', 'Track02：案内.lrc'),
        ('01.English introduction.en.wav', '01.English introduction.ja.lrc'),
        ('01.intro.zh-CN.wav', '01.intro.zh-TW.lrc'),
      ]) {
        expect(subtitleMatchRank(pair.$1, pair.$2), 0, reason: '$pair');
      }
      expect(
        subtitleMatchRank('Track01.案内（SEなし）.wav', 'Track01.案内.lrc'),
        greaterThan(0),
      );
      expect(subtitleMatchRank('01.wav', '01.txt'), greaterThan(0));
      expect(subtitleMatchRank('01.wav', '01.jpg'), 0);
    },
  );

  test(
    'parallel caption folders preserve disc identity even in a partial queue',
    () {
      final paths = ['DiscA/MP3/01.wav', 'DiscB/MP3/01.wav'];
      final captions = ['字幕/DiscA/01.lrc', '字幕/DiscB/01.lrc'];
      for (var i = 0; i < 2; i++) {
        expect(
          matchSubtitlePath(
            paths[i],
            captions,
            pathOf: (s) => s,
            audioPaths: paths,
          ),
          captions[i],
        );
      }
      for (final path in [
        'DiscB/WAV/01.wav',
        'SEなし/WAV/01.wav',
        '中文/WAV/01.wav',
      ]) {
        expect(
          matchSubtitlePath(
            path,
            ['DiscA/01.lrc'],
            pathOf: (s) => s,
            audioPaths: [path],
          ),
          isNull,
        );
      }
      expect(
        matchSubtitlePath(
          'WAV/01.wav',
          ['字幕/繁體中文/01.lrc'],
          pathOf: (s) => s,
          audioPaths: ['WAV/01.wav'],
        ),
        '字幕/繁體中文/01.lrc',
      );
    },
  );

  test(
    'indexed punctuation and language aliases agree with direct matching after key upgrade',
    () async {
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        final db = LocalLibraryDatabase.fromDatabase(raw);
        await db.subtitles.upsert([
          entry('Track01_案内.zh-CN.lrc'),
          entry('Track02_案内.zh-TW.lrc'),
        ]);
        final result = await db.subtitles.matchingCandidates(
          'RJ0123456',
          'Track01：案内♡.wav',
        );
        expect(result.single.name, 'Track01_案内.zh-CN.lrc');
        expect((await db.subtitles.stats()).count, 2);
      } finally {
        await raw.close();
      }
    },
  );

  test(
    'server candidates keep individual auth, names, fallbacks, and old session compatibility',
    () async {
      final api = KikoeruApiService()
        ..init('https://api.fixture.invalid', 'synthetic-session');
      try {
        final tracks = await onlinePlaybackTracks(
          work: fixtureWork,
          api: api,
          tree: [
            node(
              '01.wav',
              audio: true,
              url: 'https://cdn.fixture.invalid/audio',
            ),
            node('01.wav.vtt', url: '/api/media/stream/123456/1'),
            node('01.lrc', url: '/api/media/stream/123456/2'),
            node('01.wav.txt', url: '/api/media/stream/123456/3'),
            node('01.ass', hash: '123456/4', url: ''),
          ],
        );
        final track = tracks.single;
        expect(track.headers.containsKey('Authorization'), isFalse);
        expect(track.subtitleCandidates.length, 4);
        expect(track.subtitleCandidates.first.name, '01.wav.vtt');
        expect(track.subtitleCandidates.last.name, '01.wav.txt');
        expect(
          track.subtitleCandidates.map((e) => e.url),
          contains('https://api.fixture.invalid/api/media/stream/123456/4'),
        );
        expect(
          track.subtitleCandidates.every(
            (e) => e.headers['Authorization'] == 'Bearer synthetic-session',
          ),
          isTrue,
        );
        final restored = AudioTrack.fromJson(
          jsonDecode(jsonEncode(track.toJson())),
        );
        final requested = <String>[];
        final loaded = await loadPlaybackSubtitle(
          restored,
          entries: [],
          readRemoteWithHeaders: (url, headers) async {
            requested.add(url);
            expect(headers['Authorization'], 'Bearer synthetic-session');
            if (url.endsWith('/1'))
              throw const HttpException('fixture unavailable');
            if (url.endsWith('/2')) return '[00:00.00]繁體中文合成字幕';
            return null;
          },
        );
        expect(requested.length, 2);
        expect(loaded.lyrics!.lines.single.text, '繁體中文合成字幕');
        expect(loaded.source.displayName, '01.lrc');
        final old = AudioTrack.fromJson({
          'id': 'old',
          'title': '01',
          'source': 'https://old/audio',
          'subtitleUrl': 'https://old/caption',
        });
        expect(old.subtitleCandidates, isEmpty);
        expect(
          (await loadPlaybackSubtitle(
            old,
            entries: [],
            readRemote: (_) async => '[00:00.00]old',
          )).lyrics,
          isNotNull,
        );
      } finally {
        api.close();
      }
    },
  );
  test(
    'historical automatic sidecars are revalidated and URL format ignores query strings',
    () async {
      final track = AudioTrack(
        id: 'old-link',
        title: '01',
        source: '/music/DiscB/01.wav',
        originalFileName: '01.wav',
        relativePath: 'DiscB/01.wav',
        subtitlePath: '/music/DiscA/01.lrc',
      );
      final loaded = await loadPlaybackSubtitle(
        track,
        entries: [],
        readLocal: (_) async => utf8.encode('[00:00.00]wrong disc'),
      );
      expect(loaded.source.isNone, isTrue);
      final refreshed = associateLocalCaptionNodes([
        const FileNode(
          id: 1,
          workId: 1,
          isDirectory: false,
          name: '01.wav',
          relativePath: 'DiscB/01.wav',
          parentPath: 'DiscB',
          filePath: '/music/DiscB/01.wav',
          subtitlePath: '/music/DiscA/01.lrc',
        ),
      ]);
      expect(refreshed.single.subtitlePath, isNull);
      final legacy = AudioTrack(
        id: 'vtt-query',
        title: '01',
        source: 'https://audio.invalid',
        subtitleUrl: 'https://caption.invalid/01.vtt?token=synthetic',
      );
      final result = await loadPlaybackSubtitle(
        legacy,
        entries: [],
        readRemote: (_) async =>
            'WEBVTT\n\n00:00.000 --> 00:01.000\nquery caption',
      );
      expect(result.lyrics!.lines.single.text, 'query caption');
    },
  );
  test(
    'real HTTP caption requests carry API auth across CDN audio and fall back after 404',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      final listener = server.listen((request) async {
        requests.add(request.uri.path);
        if (request.headers.value(HttpHeaders.authorizationHeader) !=
            'Bearer local-fixture-session') {
          request.response.statusCode = 401;
        } else if (request.uri.path.endsWith('/bad')) {
          request.response.statusCode = 404;
        } else {
          request.response.headers.contentType = ContentType.text;
          const text = '[00:00.00]實際網路字幕驗證';
          request.response.add([
            0xff,
            0xfe,
            for (final u in text.codeUnits) ...[u & 255, u >> 8],
          ]);
        }
        await request.response.close();
      });
      final host = 'http://127.0.0.1:${server.port}';
      final api = KikoeruApiService()..init(host, 'local-fixture-session');
      try {
        final tracks = await onlinePlaybackTracks(
          work: fixtureWork,
          api: api,
          tree: [
            node(
              '01.wav',
              audio: true,
              url: 'https://cdn.fixture.invalid/audio',
            ),
            node('01.wav.vtt', url: '/bad'),
            node('01.lrc', url: '/good'),
          ],
        );
        final result = await loadPlaybackSubtitle(tracks.single, entries: []);
        expect(result.lyrics!.lines.single.text, '實際網路字幕驗證');
        expect(requests, ['/bad', '/good']);
        expect(tracks.single.headers.containsKey('Authorization'), isFalse);
        expect(result.source.url, '$host/good');
      } finally {
        api.close();
        await listener.cancel();
        await server.close(force: true);
      }
    },
  );

  test(
    'bad caption link does not remove audio; TXT must parse before use; library last includes server',
    () async {
      final api = KikoeruApiService()..init('https://fixture.invalid');
      try {
        final track = (await onlinePlaybackTracks(
          work: fixtureWork,
          api: api,
          tree: [
            node('01.wav', audio: true),
            const OnlineFileNode(type: 'text', title: '01.wav.vtt'),
            node('01.wav.txt'),
          ],
        )).single;
        expect(track.subtitleCandidates.length, 1);
        expect(
          (await loadPlaybackSubtitle(
            track,
            entries: [],
            readRemote: (_) async => 'plain script',
          )).source.isNone,
          isTrue,
        );
        expect(
          (await loadPlaybackSubtitle(
            track,
            entries: [],
            readRemote: (_) async => '[00:00.00]带时间轴',
          )).lyrics!.lines.single.text,
          '带时间轴',
        );
        final library = entry('01.lrc');
        final remote = await loadPlaybackSubtitle(
          track,
          entries: [library],
          libraryFirst: false,
          readLocal: (_) async => utf8.encode('[00:00.00]库'),
          readRemote: (_) async => '[00:00.00]站内',
        );
        expect(remote.source.origin, SubtitleOrigin.remoteUrl);
        final fallback = await loadPlaybackSubtitle(
          track,
          entries: [library],
          libraryFirst: false,
          readLocal: (_) async => utf8.encode('[00:00.00]库'),
          readRemote: (_) async => 'plain script',
        );
        expect(fallback.source.origin, SubtitleOrigin.library);
      } finally {
        api.close();
      }
    },
  );

  test(
    'local scanner validates timed TXT, excludes scripts, and never pairs unrelated single files',
    () async {
      final root = await Directory.systemTemp.createTemp('rl-upstream-local-');
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        void file(String path, String content) {
          final f = File('${root.path}/RJ123456/$path');
          f.parent.createSync(recursive: true);
          f.writeAsStringSync(content);
        }

        file('DiscA/01.wav', 'fixture');
        file('DiscA/01.wav.txt', '[00:00.00]简体时间轴');
        file('DiscB/01.wav', 'fixture');
        file('DiscB/another.lrc', '[00:00.00]不能串配');
        file('DiscB/01.txt', '纯台本');
        file('readme.txt', '说明');
        final works = await LocalLibraryScanner().scanRoots([root.path]);
        final work = works.single;
        expect(work.trackCount, 2);
        expect(
          work.nodes
              .firstWhere((e) => e.relativePath == 'DiscA/01.wav')
              .subtitlePath,
          endsWith('01.wav.txt'),
        );
        expect(
          work.nodes
              .firstWhere((e) => e.relativePath == 'DiscB/01.wav')
              .subtitlePath,
          isNull,
        );
        expect(
          work.nodes.where(
            (e) => e.name == 'readme.txt' || e.relativePath == 'DiscB/01.txt',
          ),
          isEmpty,
        );
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 16,
          withBaseTables: true,
        );
        final db = LocalLibraryDatabase.fromDatabase(raw);
        await db.replaceAll(works);
        final stored = await db.queryWorks();
        final nodes = await db.queryNodes(stored.single.id);
        expect(
          nodes.firstWhere((e) => e.name == '01.wav.txt').isSubtitleFile,
          isTrue,
        );
        final loaded = await loadPlaybackSubtitle(
          AudioTrack(
            id: 'local',
            title: '01',
            source: '${root.path}/RJ123456/DiscA/01.wav',
            originalFileName: '01.wav',
          ),
          entries: [],
        );
        expect(loaded.lyrics!.lines.single.text, '简体时间轴');
      } finally {
        await raw.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'real simplified/traditional server trees map each audio to its own directory caption',
    () async {
      final samples =
          jsonDecode(
                File(
                  'test/fixtures/translated_server_trees.json',
                ).readAsStringSync(),
              )
              as List;
      final api = KikoeruApiService()..init('https://fixture.invalid');
      final report = <Map<String, Object>>[];
      final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
        final db = LocalLibraryDatabase.fromDatabase(raw);
        for (final sample in samples) {
          final rawTree = sample['tree'] as List;
          List<OnlineFileNode> inflate(List nodes, [String parent = '']) =>
              nodes.map((item) {
                final path = parent.isEmpty
                    ? item['title'] as String
                    : '$parent/${item['title']}';
                return OnlineFileNode(
                  type: item['type'],
                  title: item['title'],
                  mediaStreamUrl:
                      'https://fixture.invalid/${Uri.encodeComponent(path)}',
                  children: inflate(item['children'] as List? ?? [], path),
                );
              }).toList();
          final tree = inflate(rawTree);
          final paths = onlineFilePaths(tree);
          expect(paths, isNotEmpty);
          final libraryEntries = <SubtitleEntry>[];
          final byLogicalPath = <String, String>{};
          for (final e in paths.entries.where(
            (e) => isSubtitleFileName(e.value),
          )) {
            final storage =
                '/fixtures/${sample['id']}/${libraryEntries.length}.vtt';
            byLogicalPath[e.value] = storage;
            libraryEntries.add(
              SubtitleEntry(
                path: storage,
                name: e.key.title,
                directory: 'RJ${sample['id']}',
                relativePath: 'RJ${sample['id']}/${e.value}',
                sizeBytes: 20,
                modifiedAt: DateTime(2026),
                source: SubtitleSource.library,
                workKey: 'RJ${sample['id']}',
                matchKey: 'legacy',
              ),
            );
          }
          await db.subtitles.upsert(libraryEntries);
          final tracks = await onlinePlaybackTracks(
            work: OnlineWork(id: sample['id'], title: 'fixture'),
            tree: tree,
            api: api,
          );
          var matched = 0, withoutTimeline = 0, libraryMatched = 0;
          for (final track in tracks) {
            if (!paths.values.contains('${track.relativePath}.vtt')) {
              // A translated work can include untranslated demo tracks. The
              // work-level language badge is not proof for every audio file.
              expect(
                track.subtitleCandidates.where((e) => !e.name.endsWith('.txt')),
                isEmpty,
                reason:
                    'Must not borrow another directory timeline: ${track.relativePath}',
              );
              final result = await loadPlaybackSubtitle(
                track,
                entries: [],
                readRemote: (_) async => 'plain script',
              );
              expect(result.source.isNone, isTrue);
              withoutTimeline++;
              continue;
            }
            final expected =
                'https://fixture.invalid/${Uri.encodeComponent('${track.relativePath}.vtt')}';
            expect(
              track.subtitleCandidates.first.url,
              expected,
              reason: '${sample['id']} ${track.relativePath}',
            );
            final result = await loadPlaybackSubtitle(
              track,
              entries: [],
              readRemote: (_) async =>
                  'WEBVTT\n\n00:00.000 --> 00:01.000\n合成驗證\n',
            );
            expect(result.lyrics!.lines.single.text, '合成驗證');
            final candidates = await db.subtitles.matchingCandidates(
              'RJ${sample['id']}',
              track.matchingName,
            );
            final local = await loadPlaybackSubtitle(
              track,
              entries: candidates,
              audioRelativePaths: tracks.map((e) => e.relativePath!),
              readLocal: (_) async =>
                  utf8.encode('WEBVTT\n\n00:00.000 --> 00:01.000\n合成库驗證\n'),
            );
            expect(
              local.source.path,
              byLogicalPath['${track.relativePath}.vtt'],
            );
            expect(local.lyrics!.lines.single.text, '合成库驗證');
            libraryMatched++;
            matched++;
          }
          report.add({
            'id': sample['id'],
            'audio': tracks.length,
            'matched': matched,
            'without_timeline': withoutTimeline,
            'indexed_library_matches': libraryMatched,
          });
        }
        final reportPath = Platform.environment['RLPLAYER_TRANSLATED_REPORT'];
        if (reportPath != null)
          File(reportPath).writeAsStringSync(
            '${const JsonEncoder.withIndent('  ').convert(report)}\n',
          );
        print(jsonEncode(report));
      } finally {
        api.close();
        await raw.close();
      }
    },
  );
}
