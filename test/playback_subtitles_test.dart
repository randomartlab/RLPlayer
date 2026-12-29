import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/services/playback_subtitles.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';

void main() {
  const track = AudioTrack(
    id: 'a',
    title: 'track01',
    source: 'https://stream/hash',
    originalFileName: 'track01.mp3',
    rjCode: 'RJ123456',
    subtitleUrl: 'https://sub',
  );
  SubtitleEntry entry(String path) => SubtitleEntry(
    path: path,
    name: 'track01.mp3.lrc',
    directory: '',
    sizeBytes: 10,
    modifiedAt: DateTime(2026),
    source: SubtitleSource.library,
    workKey: 'RJ123456',
    matchKey: 'track01',
  );
  test(
    'existing audio without persisted sidecar discovers a new double-extension caption',
    () async {
      final dir = await Directory.systemTemp.createTemp('rl-caption-refresh-');
      try {
        final audio = File('${dir.path}/01.wav')..writeAsStringSync('fixture');
        File(
          '${dir.path}/01.wav.zh-CN.lrc',
        ).writeAsStringSync('[00:00.00]new subtitle');
        final loaded = await loadPlaybackSubtitle(
          AudioTrack(id: 'old-index', title: '01', source: audio.path),
          entries: [],
        );
        expect(loaded.source.origin, SubtitleOrigin.sidecar);
        expect(loaded.lyrics!.lines.first.text, 'new subtitle');
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test('another work with the same track name cannot be loaded', () async {
    final wrong = entry('/wrong').copyWith(workKey: 'BJ654321');
    final loaded = await loadPlaybackSubtitle(
      track,
      entries: [wrong],
      readLocal: (_) async => utf8.encode('[00:00.00]wrong'),
      readRemote: (_) async => null,
    );
    expect(loaded.source.isNone, isTrue);
  });
  test(
    'unreadable library candidate falls through to next valid source',
    () async {
      final loaded = await loadPlaybackSubtitle(
        track,
        entries: [entry('/missing'), entry('/good')],
        readLocal: (path) async {
          if (path == '/missing') throw StateError('missing');
          return utf8.encode('[00:00.00]local');
        },
      );
      expect(loaded.source.origin, SubtitleOrigin.library);
      expect(loaded.source.path, '/good');
      expect(loaded.lyrics!.lines.first.text, 'local');
    },
  );
  test(
    'local failure falls back to server subtitle; no whole-library load required',
    () async {
      final loaded = await loadPlaybackSubtitle(
        track,
        entries: [entry('/missing')],
        readLocal: (_) async => throw StateError('missing'),
        readRemote: (_) async => '[00:00.00]remote',
      );
      expect(loaded.source.origin, SubtitleOrigin.remoteUrl);
    },
  );
  test(
    'old saved playback snapshots without originalFileName remain readable',
    () {
      final restored = AudioTrack.fromJson({
        'id': 'old',
        'title': 'track01',
        'source': '/music/track01.flac',
      });
      expect(restored.matchingName, 'track01.flac');
      expect(
        AudioTrack.fromJson(track.toJson()).originalFileName,
        'track01.mp3',
      );
    },
  );
  test(
    'unchanged subtitle signatures allow library refresh without resetting playback offsets',
    () async {
      Future<LoadedPlaybackSubtitle> load(String text) => loadPlaybackSubtitle(
        track,
        entries: [entry('/good')],
        readLocal: (_) async => utf8.encode(text),
      );
      final first = await load('[00:00.00]original');
      final same = await load('[00:00.00]original');
      final changed = await load('[00:00.00]updated');
      expect(same.signature, first.signature);
      expect(changed.signature, isNot(first.signature));
    },
  );
  test(
    'duplicate disc queue never borrows the other disc library caption',
    () async {
      final loaded = await loadPlaybackSubtitle(
        AudioTrack.fromJson({
          ...track.toJson(),
          'relativePath': 'B/track01.mp3',
        }),
        entries: [
          entry('/A').copyWith(relativePath: 'RJ123456/A/track01.mp3.lrc'),
        ],
        audioRelativePaths: ['A/track01.mp3', 'B/track01.mp3'],
        readLocal: (_) async => utf8.encode('[00:00.00]wrong disc'),
        readRemote: (_) async => null,
      );
      expect(loaded.source.isNone, isTrue);
    },
  );
  test(
    'original relative directory selects the matching disc subtitle',
    () async {
      final a = entry(
        '/A',
      ).copyWith(relativePath: 'RJ123456/A/track01.mp3.lrc');
      final b = entry(
        '/B',
      ).copyWith(relativePath: 'RJ123456/B/track01.mp3.lrc');
      final loaded = await loadPlaybackSubtitle(
        AudioTrack.fromJson({
          ...track.toJson(),
          'relativePath': 'B/track01.mp3',
        }),
        entries: [a, b],
        readLocal: (path) async => utf8.encode('[00:00.00]$path'),
      );
      expect(loaded.source.path, '/B');
    },
  );
}
