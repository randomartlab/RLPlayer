import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/subtitle_formats.dart';

/// 多格式字幕解析（T-B05）：ASS/SSA、SBV、TTML + 统一入口的分派。
void main() {
  group('ASS / SSA', () {
    test('标准 Format 顺序：取 Start/Text，剥除覆写块与 \\N', () {
      const ass = '''
[Script Info]
Title: sample

[V4+ Styles]
Format: Name, Fontname
Style: Default,MS Gothic

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:01:02.50,0:01:05.00,Default,,0,0,0,,{\\an8}第一句话\\N第二行
Dialogue: 0,0:00:05.00,0:00:07.00,Default,,0,0,0,,   带空白的句子
''';
      final lyrics = parseAss(ass);
      expect(lyrics, isNotNull);
      expect(lyrics!.lines.length, 2);
      // 按时间排序：5 秒那句在前。
      expect(lyrics.lines.first.text, '带空白的句子');
      expect(lyrics.lines.first.timestamp, const Duration(seconds: 5));
      expect(lyrics.lines.last.text, '第一句话 第二行'); // {\an8} 与 \N 已处理
      expect(lyrics.lines.last.timestamp.inMilliseconds, 62500);
    });

    test('非标准 Format 顺序也按字段名定位（不硬编码列号）', () {
      const ass = '''
[Events]
Format: Marked, Start, End, Name, MarginL, MarginR, MarginV, Effect, Style, Text
Dialogue: Marked=0,0:00:10.00,0:00:12.00,,0,0,0,,Default,换顺序后的字幕
''';
      final lyrics = parseAss(ass);
      expect(lyrics, isNotNull);
      expect(lyrics!.lines.single.timestamp, const Duration(seconds: 10));
      expect(lyrics.lines.single.text, '换顺序后的字幕');
    });

    test('Text 含逗号不被截断', () {
      const ass = '''
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,你好，世界，第三段
''';
      expect(parseAss(ass)!.lines.single.text, '你好，世界，第三段');
    });

    test('无 [Events] 或全注释行 → null', () {
      expect(parseAss('[Script Info]\nTitle: x'), isNull);
    });

    test('时间容忍 h:mm:ss.cs 与 h:mm:ss:cs', () {
      expect(parseAssTime('0:01:02.50'), 62500);
      expect(parseAssTime('0:01:02:50'), 62500);
      expect(parseAssTime('1:00:00.00'), 3600000);
      expect(parseAssTime('乱码'), isNull);
    });
  });

  group('SBV', () {
    test('时间行 + 多行文本，空行分隔', () {
      const sbv = '''
0:00:01.000,0:00:04.000
第一句
继续第一句

0:00:05.500,0:00:08.000
第二句
''';
      final lyrics = parseSbv(sbv);
      expect(lyrics, isNotNull);
      expect(lyrics!.lines.length, 2);
      expect(lyrics.lines.first.text, '第一句 继续第一句');
      expect(lyrics.lines.first.timestamp.inMilliseconds, 1000);
      expect(lyrics.lines.last.timestamp.inMilliseconds, 5500);
    });
  });

  group('TTML', () {
    test('clock 时间与 offset 秒都能解析，并剥内联标签', () {
      const ttml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tt xml:lang="ja"><body><div>
<p begin="00:00:01.250" end="00:00:03.000">第一行 <b>加粗</b></p>
<p begin="12.5s" end="14s">第二行</p>
<p begin="20000ms">第三行</p>
</div></body></tt>
''';
      final lyrics = parseTtml(ttml);
      expect(lyrics, isNotNull);
      expect(lyrics!.lines.length, 3);
      expect(lyrics.lines[0].timestamp.inMilliseconds, 1250);
      expect(lyrics.lines[0].text, '第一行 加粗');
      expect(lyrics.lines[1].timestamp.inMilliseconds, 12500);
      expect(lyrics.lines[2].timestamp.inMilliseconds, 20000);
    });

    test('parseTtmlTime 支持 h/m/s/ms 与 clock，无法识别返回 null', () {
      expect(parseTtmlTime('00:01:30.000'), 90000);
      expect(parseTtmlTime('90s'), 90000);
      expect(parseTtmlTime('1.5m'), 90000);
      expect(parseTtmlTime('0.025h'), 90000);
      expect(parseTtmlTime('bogus'), isNull);
    });
  });

  group('统一入口 parseSubtitle', () {
    test('按扩展名分派', () {
      expect(parseSubtitle('[Events]\n', filePath: 'a.ass'), isNull,
          reason: '只有段名没有 Dialogue 行 → 无字幕，不应假装有');
      expect(
          parseSubtitle('1\n00:00:01,000 --> 00:00:02,000\n句子\n',
              filePath: 'x.SRT')!
              .lines
              .single
              .text,
          '句子');
      expect(parseSubtitle('[00:00:01.00]歌词行', filePath: 'y.lrc')!
          .lines
          .single
          .text, '歌词行');
      // LRC 的双形态：[mm:ss.xx] 与 [hh:mm:ss.xx] 都要认。
      expect(
          parseSubtitle('[01:02:03.45]带小时', filePath: 'y.lrc')!
              .lines
              .single
              .timestamp
              .inMilliseconds,
          3723450); // 1h02m03.45s
      expect(
          parseSubtitle('[02:03.45]不带小时', filePath: 'y.lrc')!
              .lines
              .single
              .timestamp
              .inMilliseconds,
          123450);
    });

    test('无扩展名时按内容嗅探（ASS 特征）', () {
      const ass = '''
[Script Info]
ScriptType: v4.00+

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:03.00,0:00:05.00,Default,,0,0,0,,嗅探到的字幕
''';
      final parsed = parseSubtitle(ass);
      expect(parsed, isNotNull);
      expect(parsed!.lines.single.text, '嗅探到的字幕');
    });

    test('扩展名骗人（.txt 实为 SBV）也能嗅出来', () {
      const sbv = '0:00:02.000,0:00:04.000\n真字幕\n';
      expect(parseSubtitle(sbv, filePath: 'a.txt')!.lines.single.text, '真字幕');
    });
  });
}
