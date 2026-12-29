import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:kiko_local/src/services/scan_rules.dart';

void main() {
  test(
    'production matcher resolves double extensions, case, width and language suffixes',
    () {
      for (final caption in [
        '歌名.mp3.lrc',
        '歌名.wav.vtt',
        '歌名.flac.srt',
        '歌名.zh-CN.lrc',
        '歌名.wav【繁體中文】.lrc',
        '歌名【繁體中文】.wav.lrc',
      ]) {
        expect(
          subtitleMatchRank('歌名.wav', caption),
          greaterThan(0),
          reason: caption,
        );
      }
      expect(
        audioMatchKey('ＴＲＡＣＫ ０１．ＷＡＶ'),
        subtitleMatchKey('track_01.wav.lrc'),
      );
      expect(subtitleMatchRank('song.aiff', 'song.lrc'), greaterThan(0));
      expect(subtitleMatchRank('song.tak', 'song.tak.vtt'), 4);
      expect(subtitleMatchRank('01.wav', '10.lrc'), 0);
      expect(subtitleMatchRank('.mp3', '.mp3.lrc'), 0);
      expect(
        subtitleDirectoryMatches('DiscA/01.mp3', 'RJ123456/DiscA/01.lrc'),
        isTrue,
      );
      expect(subtitleDirectoryMatches('AB/01.mp3', 'A/B/01.lrc'), isFalse);
      expect(subtitleMatchRank('01 part A.wav', '01 part B.lrc'), 0);
    },
  );
  test(
    'exact filename wins over a language alias regardless of directory enumeration',
    () {
      expect(
        matchSubtitleFor('01.wav', [
          '01.zh-CN.lrc',
          '01.wav.lrc',
        ], nameOf: (s) => s),
        '01.wav.lrc',
      );
    },
  );
  test(
    'codec copies share captions while disc and edit identities survive',
    () {
      const audio = ['mp3/Track1.案内.mp3', 'WAV/Track1.案内.wav'];
      for (final path in audio) {
        expect(
          matchSubtitlePath(
            path,
            ['RJ123456/Track1.案内.lrc'],
            pathOf: (s) => s,
            audioPaths: audio,
          ),
          'RJ123456/Track1.案内.lrc',
        );
        expect(
          matchSubtitlePath(
            path,
            ['RJ123456/字幕/Track1.案内.lrc'],
            pathOf: (s) => s,
            audioPaths: audio,
          ),
          'RJ123456/字幕/Track1.案内.lrc',
        );
      }
      const discs = [
        'DiscA/mp3/01.mp3',
        'DiscA/WAV/01.wav',
        'DiscB/WAV/01.wav',
      ];
      for (final path in discs.take(2)) {
        expect(
          matchSubtitlePath(
            path,
            ['RJ123456/DiscA/01.lrc'],
            pathOf: (s) => s,
            audioPaths: discs,
          ),
          'RJ123456/DiscA/01.lrc',
        );
      }
      expect(
        matchSubtitlePath(
          discs.last,
          ['RJ123456/DiscA/01.lrc'],
          pathOf: (s) => s,
          audioPaths: discs,
        ),
        isNull,
      );
      // 语言目录互斥仍然生效。
      expect(
        matchSubtitlePath(
          '中文/WAV/01.wav',
          ['RJ123456/01.lrc'],
          pathOf: (s) => s,
          audioPaths: ['日本語/MP3/01.mp3', '中文/WAV/01.wav'],
        ),
        isNull,
      );
      // 1.13.1：无音效/格式版是同一个内容的不同混音，互配。
      for (final paths in [
        ['本編/WAV/01.wav', 'SEなし/WAV/01.wav'],
        ['MP3版/01.mp3', 'WAV版/01.wav'],
      ]) {
        expect(
          matchSubtitlePath(
            paths.last,
            ['RJ123456/01.lrc'],
            pathOf: (s) => s,
            audioPaths: paths,
          ),
          'RJ123456/01.lrc',
        );
      }
      expect(
        subtitleMatchRank('Track1.案内SEなし.wav', 'Track1.案内.lrc'),
        greaterThan(0),
      );
    },
  );
  test('exact directory wins over equivalent codec or shared captions', () {
    const captions = [
      'RJ123456/01.wav.lrc',
      'RJ123456/WAV/01.lrc',
      'RJ123456/mp3/01.lrc',
    ];
    expect(
      matchSubtitlePath(
        'mp3/01.mp3',
        captions,
        pathOf: (s) => s,
        audioPaths: ['mp3/01.mp3', 'WAV/01.wav'],
      ),
      captions.last,
    );
    expect(
      matchSubtitlePath(
        'DiscB/mp3/01.mp3',
        ['RJ123456/DiscA/01.lrc'],
        pathOf: (s) => s,
        audioPaths: ['DiscB/mp3/01.mp3'],
      ),
      isNull,
    );
  });
  test('scanner uses the production matcher for multiple tracks', () {
    expect(
      associateSameName(['01.wav', '02.wav'], ['０１．ｗａｖ．ｌｒｃ', '02.zh-CN.lrc']),
      {'01.wav': '０１．ｗａｖ．ｌｒｃ', '02.wav': '02.zh-CN.lrc'},
    );
  });
  test(
    'duplicate disc names cannot borrow another disc caption; unique subfolders work',
    () {
      final captions = ['DiscA/01.lrc', '字幕/02.zh-CN.lrc'];
      expect(
        matchSubtitlePath(
          'DiscB/01.wav',
          captions,
          pathOf: (s) => s,
          audioPaths: ['DiscA/01.wav', 'DiscB/01.wav'],
        ),
        isNull,
      );
      expect(
        matchSubtitlePath(
          'DiscA/01.wav',
          captions,
          pathOf: (s) => s,
          audioPaths: ['DiscA/01.wav', 'DiscB/01.wav'],
        ),
        'DiscA/01.lrc',
      );
      expect(
        matchSubtitlePath(
          '音频/02.wav',
          captions,
          pathOf: (s) => s,
          audioPaths: ['音频/02.wav'],
        ),
        '字幕/02.zh-CN.lrc',
      );
    },
  );
}
