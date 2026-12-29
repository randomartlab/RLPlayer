import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/online_playback.dart';

const _work = OnlineWork(id: 123456, sourceId: 'RJ123456', title: 'Queue fixture');
const _audio = OnlineFileNode(type: 'audio', title: '01.mp3', hash: 'disc-a');
const _folder = OnlineFileNode(type: 'folder', title: 'Disc A', children: [_audio]);
const _other = OnlineFileNode(type: 'audio', title: '01.mp3', hash: 'disc-b');
const _otherFolder = OnlineFileNode(type: 'folder', title: 'Disc B', children: [_other]);

void main() {
  late Directory root;
  late KikoeruApiService api;
  var nextId = 0;

  setUp(() {
    root = Directory.systemTemp.createTempSync('online-playback-');
    api = KikoeruApiService()..init('https://fixture.test');
  });

  tearDown(() {
    api.close();
    root.deleteSync(recursive: true);
  });

  FileNode local(
    String diskPath, {
    String? relativePath,
    bool video = false,
    bool image = false,
    bool subtitle = false,
  }) {
    final file = File('${root.path}/$diskPath')
      ..createSync(recursive: true)
      ..writeAsStringSync('source fixture');
    final relative = relativePath ?? diskPath;
    return FileNode(
      id: nextId++,
      workId: _work.id,
      isDirectory: false,
      name: diskPath.split('/').last,
      relativePath: relative,
      parentPath: relative.split('/').first,
      filePath: file.path,
      isVideoFile: video,
      isImageFile: image,
      isSubtitleFile: subtitle,
    );
  }

  for (final (ext, video, image, subtitle) in [
    ('mp4', true, false, false),
    ('png', false, true, false),
    ('srt', false, false, true),
  ]) {
    test('an exact indexed path cannot use .$ext as audio', () async {
      final invalid = local(
        'extras/01.$ext',
        relativePath: 'Disc A/01.mp3',
        video: video,
        image: image,
        subtitle: subtitle,
      );
      final tracks = await onlinePlaybackTracks(
        work: _work,
        tree: [_folder],
        api: api,
        localNodes: [invalid],
      );
      expect(tracks.single.source, api.nodeStreamUrl(_audio));
    });
  }

  test('a unique same-stem video is not a local audio fallback', () async {
    final tracks = await onlinePlaybackTracks(
      work: _work,
      tree: [_folder],
      api: api,
      localNodes: [local('extras/01.mp4', video: true)],
    );
    expect(tracks.single.source, api.nodeStreamUrl(_audio));
  });

  test('unique audio fallback ignores same-name extras and invalid index entries', () async {
    final valid = local('other editions/01.FLAC');
    final tracks = await onlinePlaybackTracks(
      work: _work,
      tree: [_folder],
      api: api,
      localNodes: [
        local('extras/01.mp4', video: true),
        local('unflagged/01.mp4'),
        local('extras/01.png', image: true),
        local('extras/01.srt', subtitle: true),
        local('stale flags/01.mp3', relativePath: 'Disc A/01.mp3', image: true),
        valid,
      ],
    );
    expect(tracks.single.source, valid.filePath);
  });

  test('valid exact audio wins even when both sides contain duplicates', () async {
    final exact = local('Disc A/01.mp3');
    final tracks = await onlinePlaybackTracks(
      work: _work,
      tree: [_otherFolder, _folder],
      api: api,
      localNodes: [local('elsewhere/01.flac'), exact],
    );
    expect(tracks.map((t) => t.relativePath), ['Disc A/01.mp3', 'Disc B/01.mp3']);
    expect(tracks.map((t) => t.source), [exact.filePath, api.nodeStreamUrl(_other)]);
  });

  test('either side being ambiguous keeps remote sources', () async {
    final first = local('elsewhere/01.flac');
    final second = local('another folder/01.wav');
    final multipleLocal = await onlinePlaybackTracks(
      work: _work,
      tree: [_folder],
      api: api,
      localNodes: [first, second],
    );
    expect(multipleLocal.single.source, api.nodeStreamUrl(_audio));
    final multipleOnline = await onlinePlaybackTracks(
      work: _work,
      tree: [_otherFolder, _folder],
      api: api,
      localNodes: [first],
    );
    expect(multipleOnline.map((t) => t.source), [api.nodeStreamUrl(_audio), api.nodeStreamUrl(_other)]);
  });

  test('removed files never become sources; remote captions still match', () async {
    final exact = local('Disc A/01.mp3');
    final fallback = local('elsewhere/01.flac');
    File(exact.filePath!).deleteSync();
    File(fallback.filePath!).deleteSync();
    const caption = OnlineFileNode(type: 'text', title: '01.mp3.zh-CN.srt', hash: 'caption');
    const unrelated = OnlineFileNode(type: 'text', title: 'notes.srt', hash: 'notes');
    const localOnly = OnlineFileNode(type: 'audio', title: '02.mp3');
    final removed = local('Disc A/02.mp3');
    File(removed.filePath!).deleteSync();
    final tracks = await onlinePlaybackTracks(
      work: _work,
      tree: const [OnlineFileNode(type: 'folder', title: 'Disc A', children: [_audio, localOnly, caption, unrelated])],
      api: api,
      localNodes: [exact, fallback, removed],
    );
    expect(tracks.single.source, api.nodeStreamUrl(_audio));
    expect(tracks.single.subtitleCandidates.map((c) => c.url), [api.nodeStreamUrl(caption)]);
  });
}
