/// LRC 歌词解析与时间轴定位（PRD §5.6.4、§5.9.2）。
///
/// 歌词 seek 联动的统一入口是 [Lyrics.lineIndexAt]：seek 事件与播放 tick
/// 事件都通过"定位到时刻 t"的同一算法求目标行，避免两套逻辑漂移。
class LyricLine {
  final Duration timestamp;
  final String text;

  const LyricLine({required this.timestamp, required this.text});
}

class Lyrics {
  /// 已按时间戳升序排序的歌词行。
  final List<LyricLine> lines;

  const Lyrics({required this.lines});

  bool get isEmpty => lines.isEmpty;

  /// 解析 LRC 文本；支持多时间戳行 `[mm:ss.xx][mm:ss.xx] 歌词`、
  /// 增强格式行内 `<mm:ss.xx>`（行内时间标签解析后剥离）、重复时间戳保留多行。
  /// 解析不出任何时间戳行时返回 null。
  static Lyrics? parse(String content) {
    final lines = <LyricLine>[];
    // 同时支持 `[mm:ss.xx]` 与 `[hh:mm:ss.xx]`（后者在导出的歌词文件里很常见，
    // 此前正则不认，整份歌词会被判为"解析不出"）。
    final timestampRegex = RegExp(
      r'\[(\d{1,3}):(\d{1,2})(?::(\d{1,2}))?(?:[.:](\d{1,3}))?\]',
    );
    final enhancedRegex = RegExp(r'<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>');

    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final matches = timestampRegex.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;

      // 时间标签之后的剩余文本（剥离所有行首时间标签与行内增强标签）。
      var text = rawLine.substring(matches.last.end).trim();
      text = text.replaceAll(enhancedRegex, '').trim();

      for (final match in matches) {
        final first = int.parse(match.group(1)!);
        final second = int.parse(match.group(2)!);
        final third = match.group(3);
        // 有第三段 → hh:mm:ss；否则 → mm:ss。
        final hours = third != null ? first : 0;
        final minutes = third != null ? second : first;
        final seconds = third != null ? int.parse(third) : second;
        final fractionRaw = match.group(4) ?? '0';
        // 分数位按位数归一化：".5" = 500ms，".05" = 50ms，".005" = 5ms。
        final fraction = fractionRaw.length <= 3
            ? int.parse(fractionRaw.padRight(3, '0'))
            : int.parse(fractionRaw.substring(0, 3));
        final timestamp = Duration(
          milliseconds:
              hours * 3600000 + minutes * 60000 + seconds * 1000 + fraction,
        );
        lines.add(LyricLine(timestamp: timestamp, text: text));
      }
    }

    if (lines.isEmpty) return null;
    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return Lyrics(lines: lines);
  }

  /// 二分查找时间戳 ≤ [t] 的最后一行（PRD §5.6.4 定位算法）。
  ///
  /// - t 早于首行时间戳 → 返回 0（定位首行）；
  /// - t 晚于末行 → 返回最后一行；
  /// - 空歌词返回 -1。
  int lineIndexAt(Duration t) {
    if (lines.isEmpty) return -1;

    var low = 0;
    var high = lines.length - 1;
    var result = 0;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      if (lines[mid].timestamp <= t) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  /// 整体平移时间轴（T-B01 调轴）。
  ///
  /// [offset] 为正 = 字幕往后推（听感上"字幕来早了"要给正值）。
  ///
  /// 平移后**早于 0 时刻的行会被丢掉**而不是钳到 0：钳住会让开头几行全部
  /// 挤在 0 时刻、随播放一起闪，比少显示几行更误导人。这只发生在往前推
  /// （负偏移）时；丢了几行由 [droppedByShift] 报给调用方，必须告知用户。
  Lyrics shiftedBy(Duration offset) {
    if (offset == Duration.zero) return this;
    final out = <LyricLine>[];
    for (final line in lines) {
      final next = line.timestamp + offset;
      if (next.isNegative) continue;
      out.add(LyricLine(timestamp: next, text: line.text));
    }
    return Lyrics(lines: out);
  }

  /// 被 [shiftedBy] 丢掉的行数（早于 0 的行）。
  /// 只有**往前推**（负偏移）才会把行推出时间轴起点；往后推只会让首行
  /// 变晚，不会丢行。
  ///
  /// 早先这里写的是 `offset.isNegative → return 0`，方向整个反了：正负
  /// 两种情况都返回 0，于是 UI 上"开头 N 句已被推掉"永远不会显示，
  /// 用户看到的是"调完轴头几句字幕没了"却没有任何解释。
  int droppedByShift(Duration offset) {
    if (!offset.isNegative) return 0;
    return lines.where((line) => (line.timestamp + offset).isNegative).length;
  }

  /// 导出为 LRC 文本（调轴结果落盘用，T-B01）。
  ///
  /// 时间戳写 `[mm:ss.xx]`（百分秒）：这是圈内最通用的写法，多数播放器
  /// 与本站的 `.lrc` 都是这个格式。空歌词返回空串——**不返回一份只有
  /// 头部信息的空文件**，那种文件看着像成功了，打开才发现什么都没有。
  String toLrc({String? title, String? artist}) {
    if (lines.isEmpty) return '';
    final buffer = StringBuffer();
    if (title != null && title.trim().isNotEmpty) {
      buffer.writeln('[ti:${title.trim()}]');
    }
    if (artist != null && artist.trim().isNotEmpty) {
      buffer.writeln('[ar:${artist.trim()}]');
    }
    // 按时间升序写（调用方可能已经过了 seek，顺序不该依赖传入时机）。
    final sorted = [...lines]
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    for (final line in sorted) {
      buffer.writeln('[${_stamp(line.timestamp)}]${line.text}');
    }
    return buffer.toString();
  }

  /// 导出双语 LRC：原文行在前、译文行紧随其后。
  ///
  /// 为什么不写同一个时间戳：[Lyrics.parse] 允许重复时间戳保留多行，但
  /// 两行戳相同时 `[...lines]..sort(...)` 的相对顺序**没有保证**（Dart 的
  /// List.sort 不稳定），"当前行"会在原文与译文之间随机跳。译文行往后挪
  /// 一个百分秒（10ms，人眼无差别）换来确定的先后。
  /// 挪 1ms 不行：`.lrc` 只有百分秒粒度，1ms 会被 [_stamp] 截成同一戳。
  ///
  /// 也不是"只存译文"：那样原文永久丢失，播放器里再无切回原文的可能。
  /// 没有译文的行不重复输出原文（否则会看到两行一模一样的字）。
  String toBilingualLrc(Map<String, String> translation) {
    if (lines.isEmpty) return '';
    final buffer = StringBuffer();
    final sorted = [...lines]
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    for (final line in sorted) {
      buffer.writeln('[${_stamp(line.timestamp)}]${line.text}');
      final translated =
          translation[line.text] ?? translation[line.text.trim()];
      if (translated != null && translated.trim() != line.text.trim()) {
        buffer.writeln(
          '[${_stamp(line.timestamp + const Duration(milliseconds: 10))}]'
          '$translated',
        );
      }
    }
    return buffer.toString();
  }

  static String _stamp(Duration t) {
    final total = t.inMilliseconds.clamp(0, 0x7FFFFFFF);
    final minutes = (total ~/ 60000).toString().padLeft(2, '0');
    final seconds = ((total ~/ 1000) % 60).toString().padLeft(2, '0');
    final centis = ((total % 1000) ~/ 10).toString().padLeft(2, '0');
    return '$minutes:$seconds.$centis';
  }
}
