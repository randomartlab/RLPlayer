import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';

String? match(
  String audio,
  List<String> captions, {
  required List<String> audioPaths,
  bool allowNumbered = true,
}) {
  return matchSubtitlePath(
    audio,
    captions,
    pathOf: (s) => s,
    audioPaths: audioPaths,
    allowNumberedAlignment: allowNumbered,
  );
}

void main() {
  group('版本标注归一化（比较用，不改显示名）', () {
    test('剥掉音效/格式/音质/演出标注', () {
      expect(normalizeVersionTag('Track1.案内SEなし'), 'track1.案内');
      expect(normalizeVersionTag('Track1.案内 SEなし'), 'track1.案内');
      expect(normalizeVersionTag('Track1.案内・効果音無し'), 'track1.案内・');
      // 括号保留给 normalizeForMatching 去掉；比较键相同。
      expect(
        normalizeForMatching(normalizeVersionTag('(NOSE)succubus old sister1')),
        'succubusoldsister1',
      );
      expect(normalizeVersionTag('02_WAV版'), '02_');
      expect(normalizeVersionTag('03 無音効'), '03 無音効');
      expect(normalizeVersionTag('03 无音效'), '03');
      expect(normalizeVersionTag('04 高音質FLAC'), '04 高音質');
      expect(normalizeVersionTag('完全版'), '完全');
      expect(normalizeVersionTag('se_off'), '');
    });

    test('只在独立词边界匹配，不误伤英文单词', () {
      expect(normalizeVersionTag('wave'), 'wave');
      expect(normalizeVersionTag('seaside'), 'seaside');
      expect(normalizeVersionTag('nosegay'), 'nosegay');
      expect(normalizeVersionTag('house of cards'), 'house of cards');
      expect(normalizeVersionTag('losers'), 'losers');
    });

    test('带/不带 SEなし 后缀的同一曲命中', () {
      expect(
        subtitleMatchRank('Track1.案内SEなし.wav', 'Track1.案内.lrc'),
        greaterThan(0),
      );
      expect(
        subtitleMatchRank('(NOSE)succubus old sister1.mp3', 'succubus old sister1.lrc'),
        greaterThan(0),
      );
      // 精确名仍拿最高档。
      expect(subtitleMatchRank('01.mp3', '01.mp3.lrc'), 4);
    });
  });

  group('跨目录：目录身份折叠纯转码/纯版本目录', () {
    test('01_WAV / 02_MP3 / 03_SEなし 之间互配', () {
      final audio = [
        'RJ372714/01_WAV/TRACK01_朝.wav',
        'RJ372714/01_WAV/TRACK02_昼.wav',
      ];
      final caps = [
        'RJ372714/02_MP3/TRACK01_朝.lrc',
        'RJ372714/03_SEなし/TRACK02_昼SEなし.lrc',
      ];
      for (final a in audio) {
        final hit = match(a, caps, audioPaths: [...audio, ...caps.map((c) => c.replaceAll('.lrc', '.mp3'))]);
        expect(hit, isNotNull, reason: a);
        expect(hit, contains(a.contains('TRACK01') ? 'TRACK01_朝' : 'TRACK02_昼'));
      }
    });

    test('本編 与 SEなし 折叠为同一身份', () {
      final hit = match(
        'RJ372766/SEなし/2_本編.wav',
        ['RJ372766/2_本編/2_本編.lrc'],
        audioPaths: ['RJ372766/2_本編/2_本編.wav', 'RJ372766/SEなし/2_本編.wav'],
        allowNumbered: false,
      );
      expect(hit, 'RJ372766/2_本編/2_本編.lrc');
    });

    test('DiscA / DiscB 仍互斥', () {
      final audio = [
        'RJ123456/DiscA/WAV/01.wav',
        'RJ123456/DiscB/WAV/01.wav',
      ];
      final caps = ['RJ123456/DiscA/字幕/01.lrc'];
      expect(match(audio.first, caps, audioPaths: audio, allowNumbered: false), caps.first);
      expect(match(audio.last, caps, audioPaths: audio), isNull);
    });

    test('语言目录仍互斥', () {
      expect(
        subtitleMatchRank('01.案内.ja.wav', '01.介绍.zh-CN.lrc'),
        0,
      );
      expect(
        match(
          'RJ1/日语/MP3/01.案内.ja.wav',
          ['RJ1/中文/01.介绍.zh-CN.lrc'],
          audioPaths: ['RJ1/日语/MP3/01.案内.ja.wav', 'RJ1/日语/MP3/02.休憩.ja.wav'],
        ),
        isNull,
      );
    });
  });

  group('编号兜底与守卫', () {
    test('无音效版只剩编号时按同作品同编号配对', () {
      final audio = [
        'RJ01290963/本編/01 介绍.wav',
        'RJ01290963/本編/02 休息.wav',
        'RJ01290963/本編/03 暴露.wav',
      ];
      final caps = [
        'RJ01290963/无音效/01 无音效.lrc',
        'RJ01290963/无音效/02 无音效.lrc',
        'RJ01290963/无音效/03 无音效.lrc',
      ];
      final hit = match(audio[2], caps, audioPaths: audio);
      expect(hit, caps[2]);
    });

    test('SFX_only / 只有音效 / 无人声 永不配歌词', () {
      for (final a in [
        'RJ01347125/SFX_only/05_只有音效_无人声.wav',
        'RJ01347125/05_只有音效_无人声_只有音效_无人声.lrc',
      ]) {
        expect(isSfxOnlyAudioPath(a), isTrue, reason: a);
      }
      expect(
        match(
          'RJ01347125/SFX_only/05_只有音效_无人声.wav',
          ['RJ01347125/SFX_only/05_只有音效_无人声.lrc'],
          audioPaths: ['RJ01347125/SFX_only/05_只有音效_无人声.wav'],
          allowNumbered: false,
        ),
        isNull,
      );
    });

    test('编号集合不一致（部分/挪号）不猜', () {
      final audio = ['RJ1/A/01 甲.wav', 'RJ1/A/02 乙.wav'];
      expect(
        match(audio.first, ['RJ1/A/01 其他.lrc', 'RJ1/A/03 其他.lrc'], audioPaths: audio),
        isNull,
      );
    });
  });

  group('受控模糊档', () {
    test('同目录同编号、相似度过阈值、候选唯一时命中', () {
      final audio = ['RJ9/album/Track01 案内.wav', 'RJ9/album/Track02 休憩.wav'];
      final hit = match(audio.first, ['RJ9/album/Track01 案内书.lrc'], audioPaths: audio);
      expect(hit, 'RJ9/album/Track01 案内书.lrc');
    });

    test('跨目录身份或编号不同不启用', () {
      final audio = ['RJ9/DiscA/01 案内.wav', 'RJ9/DiscA/02 休憩.wav'];
      expect(
        match('RJ9/DiscB/01 案内.wav', ['RJ9/DiscA/01 案内书.lrc'], audioPaths: audio),
        isNull,
      );
      expect(
        match(audio.first, ['RJ9/DiscA/02 案内书.lrc'], audioPaths: audio),
        isNull,
      );
    });
  });
}
