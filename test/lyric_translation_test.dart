import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/services/lyric_translation.dart';

/// 整篇字幕翻译（T-B02）：待译行收集、进度回报、双语导出、行映射回落。
void main() {
  Lyrics lyrics(List<(int, String)> rows) => Lyrics(
    lines: [
      for (final (ms, text) in rows)
        LyricLine(
          timestamp: Duration(milliseconds: ms),
          text: text,
        ),
    ],
  );

  /// 假 batch：记录收到的文本，返回"原文→『译』+原文"。
  Future<Map<String, String>> fakeBatch(
    List<String> texts,
    void Function(int done, int total)? onProgress,
    Set<String> fail,
  ) async {
    final map = <String, String>{};
    for (var i = 0; i < texts.length; i++) {
      if (!fail.contains(texts[i])) map[texts[i]] = '译·${texts[i]}';
      onProgress?.call(i + 1, texts.length);
    }
    return map;
  }

  group('待译行收集', () {
    test('中文行、空行、♪ 占位、纯符号行都不进队列', () {
      final l = lyrics([
        (0, '已经是中文的一句'),
        (1000, '   '),
        (2000, '♪'),
        (3000, '1.'),
        (4000, 'こんにちは'),
      ]);
      expect(translatableTexts(l), ['こんにちは']);
    });

    test('重复句只请求一次（省配额）', () {
      final l = lyrics([(0, 'la la'), (1000, 'la la'), (2000, 'oh')]);
      expect(translatableTexts(l), ['la la', 'oh']);
    });

    test('收集时 trim，所以行首带空格的字幕也能查回译文', () async {
      final l = lyrics([(0, '  hello world')]);
      expect(translatableTexts(l), ['hello world']);
      final result = await translateLyrics(
        l,
        batch: (t, p) => fakeBatch(t, p, {}),
      );
      // 显示时拿的是未 trim 的原文，必须仍能命中。
      expect(translationFor(result.map, '  hello world'), '译·hello world');
    });
  });

  group('translateLyrics', () {
    test('进度按请求数回报（不是字幕行数）', () async {
      final l = lyrics([(0, 'a'), (1000, '中文'), (2000, 'b')]);
      final seen = <(int, int)>[];
      await translateLyrics(
        l,
        batch: (t, p) => fakeBatch(t, p, {}),
        onProgress: (done, total) => seen.add((done, total)),
      );
      expect(seen, [(1, 2), (2, 2)]);
    });

    test('没有可译内容时 attempted=0 且不算失败', () async {
      final result = await translateLyrics(
        lyrics([(0, '全中文的一句')]),
        batch: (t, p) async => {},
      );
      expect(result.isEmpty, isTrue);
      expect(result.attempted, 0);
      expect(result.error, isNull);
    });

    test('整批异常要带出原因，不能变成"翻译了 0 行"的静默失败', () async {
      final result = await translateLyrics(
        lyrics([(0, 'hello')]),
        batch: (t, p) async => throw Exception('429 Too Many Requests'),
      );
      expect(result.isEmpty, isTrue);
      expect(result.attempted, 1);
      expect(result.error, contains('429'));
    });

    test('部分行失败时其余照常可用（失败行由显示侧回落原文）', () async {
      final result = await translateLyrics(
        lyrics([(0, 'one'), (1000, 'two')]),
        batch: (t, p) => fakeBatch(t, p, {'two'}),
      );
      expect(result.translatedCount, 1);
      expect(translationFor(result.map, 'two'), isNull);
    });
  });

  group('toBilingualLrc', () {
    test('原文行在前、译文行紧随，且时间戳不同（避免排序不稳定）', () {
      final l = lyrics([(0, 'hello'), (1000, 'world')]);
      final out = l.toBilingualLrc({'hello': '你好', 'world': '世界'});
      final lines = out.trim().split('\n');
      expect(lines[0], '[00:00.00]hello');
      expect(lines[1], '[00:00.01]你好');
      expect(lines[2], '[00:01.00]world');
      expect(lines[3], '[00:01.01]世界');
    });

    test('同一句重复出现时，每个时间戳都各出一份双语', () {
      final l = lyrics([(0, 'la'), (5000, 'la')]);
      final lines = l.toBilingualLrc({'la': '啦'}).trim().split('\n');
      expect(lines, [
        '[00:00.00]la',
        '[00:00.01]啦',
        '[00:05.00]la',
        '[00:05.01]啦',
      ]);
    });

    test('无译文的行不重复输出原文（否则看到两行一样的字）', () {
      final l = lyrics([(0, 'unknown')]);
      expect(l.toBilingualLrc({'别的': 'x'}).trim().split('\n'), [
        '[00:00.00]unknown',
      ]);
    });

    test('译文与原文相同时也不重复输出', () {
      final l = lyrics([(0, 'la')]);
      expect(l.toBilingualLrc({'la': 'la'}).trim().split('\n'), [
        '[00:00.00]la',
      ]);
    });

    test('空字幕返回空串，不产出只有头的文件', () {
      expect(Lyrics(lines: const []).toBilingualLrc({'a': 'b'}), isEmpty);
    });

    test('导出结果能被解析回来，且译文行严格晚于原文行', () {
      final l = lyrics([(0, 'hello'), (1000, 'world')]);
      final parsed = Lyrics.parse(l.toBilingualLrc({'hello': '你好'}))!;
      expect(parsed.lines.length, 3);
      final hello = parsed.lines
          .where((e) => e.text == 'hello' || e.text == '你好')
          .toList();
      expect(hello[0].timestamp, lessThan(hello[1].timestamp));
      expect(hello[0].text, 'hello');
    });
  });
}
