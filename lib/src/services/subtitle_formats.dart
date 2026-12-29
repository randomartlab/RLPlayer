/// 字幕/歌词多格式统一入口（T-B05，对齐 kikoflu 的 LRC/VTT/SBV/ASS/TTML 五类解析）。
///
/// 现有实现只认 lrc + vtt/srt；ASMR 圈常见的生肉字幕是 `.ass`（压制组）与
/// YouTube 抓取下来的 `.sbv`，官方 kikoeru 站点还会给 `.ttml`。
/// 此前这些文件即便躺在目录里也加载不上，用户看到的是"无字幕"。
library;

import '../models/lyric.dart';
import 'subtitle_parser.dart';

/// 按扩展名 + 内容特征解析字幕文本。无法解析返回 null（绝不抛异常）。
///
/// [filePath] 只为拿扩展名；扩展名不可信时按内容嗅探。
Lyrics? parseSubtitle(String content, {String? filePath}) {
  final ext = _extensionOf(filePath);
  final trimmed = content.trimLeft();

  // 1) 明确扩展名优先（最快且最不容易误判）。
  switch (ext) {
    case '.lrc':
    case '.lyric':
      return Lyrics.parse(content);
    case '.ass':
    case '.ssa':
      return parseAss(content);
    case '.sbv':
      return parseSbv(content);
    case '.ttml':
    case '.xml':
      return parseTtml(content) ?? parseVttOrSrt(content);
    case '.vtt':
    case '.srt':
      return parseVttOrSrt(content);
  }

  // 2) 无扩展名/扩展名不可信 → 内容嗅探。
  if (trimmed.startsWith('[Script Info]') ||
      trimmed.contains('Default: {\\') ||
      RegExp(r'^Dialogue:', multiLine: true).hasMatch(trimmed)) {
    return parseAss(content);
  }
  if (trimmed.startsWith('<?xml') || trimmed.startsWith('<tt')) {
    return parseTtml(content);
  }
  if (trimmed.startsWith('WEBVTT') ||
      RegExp(r'\d{2}:\d{2}:\d{2}[.,]\d{3}\s*-->').hasMatch(trimmed)) {
    return parseVttOrSrt(content);
  }
  if (RegExp(
    r'^\d{1,2}:\d{2}:\d{2}\.\d{3},\d{1,2}:\d{2}:\d{2}\.\d{3}',
    multiLine: true,
  ).hasMatch(trimmed)) {
    return parseSbv(content);
  }
  // 3) 最后按 LRC 试（[mm:ss.xx] 时间戳）。
  return Lyrics.parse(content);
}

String _extensionOf(String? path) {
  if (path == null) return '';
  if (path.startsWith('http://') || path.startsWith('https://')) {
    path = Uri.tryParse(path)?.path ?? path;
  }
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return '';
  return path.substring(dot).toLowerCase();
}

/// ASS / SSA 解析：取 `[Events]` 段的 `Dialogue:` 行，
/// 按 `Format:` 声明的字段顺序取 Start/End/Text（字段顺序因文件而异，
/// 不能硬编码列号——这是 ass 最容易解析错位的地方）。
Lyrics? parseAss(String content) {
  final lines = content.replaceAll('\r\n', '\n').split('\n');
  var inEvents = false;
  var formatFields = <String>[
    'Layer',
    'Style',
    'Name',
    'MarginL',
    'MarginR',
    'MarginV',
    'Effect',
    'Text',
  ]; // ASS 默认顺序（V4+ 不含 Start/End，需要显式 Format 行才可靠）
  var startIndex = -1;
  var endIndex = -1;
  var textIndex = -1;

  final out = <LyricLine>[];
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[')) {
      inEvents = line.toLowerCase() == '[events]';
      continue;
    }
    if (!inEvents) continue;

    if (line.toLowerCase().startsWith('format:')) {
      formatFields = line
          .substring('format:'.length)
          .split(',')
          .map((f) => f.trim().toLowerCase())
          .toList();
      startIndex = formatFields.indexOf('start');
      endIndex = formatFields.indexOf('end');
      textIndex = formatFields.indexOf('text');
      continue;
    }
    if (!line.toLowerCase().startsWith('dialogue:')) continue;

    final body = line.substring('dialogue:'.length);
    // Text 字段总在最后，可能含逗号 → 只在它之前的字段上切分。
    final parts = body.split(',');
    if (parts.length < 2) continue;
    final startIdx = startIndex >= 0 ? startIndex : 1;
    final endIdx = endIndex >= 0 ? endIndex : 2;
    final textIdx = textIndex >= 0
        ? textIndex
        : (parts.length - 1); // 兜底：最后一段就是 Text。
    if (parts.length <= startIdx || parts.length <= endIdx) continue;

    final startMs = parseAssTime(parts[startIdx].trim());
    final rawText = textIdx >= parts.length
        ? parts.last
        : parts.sublist(textIdx).join(',');
    final text = cleanAssText(rawText);
    if (startMs != null && text.isNotEmpty) {
      out.add(
        LyricLine(
          timestamp: Duration(milliseconds: startMs),
          text: text,
        ),
      );
    }
  }

  if (out.isEmpty) return null;
  out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return Lyrics(lines: out);
}

/// ASS 时间：`h:mm:ss.cs`（百分秒），也容忍 `h:mm:ss:cs` 与 `mm:ss.cs`。
int? parseAssTime(String value) {
  final match = RegExp(
    r'^(\d{1,2}):(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?$',
  ).firstMatch(value);
  if (match == null) return null;
  final h = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final s = int.parse(match.group(3)!);
  final fracRaw = match.group(4) ?? '0';
  // 百分秒 → 毫秒（'50' → 500ms）。
  final cs = int.parse(
    fracRaw.length <= 2 ? fracRaw.padLeft(2, '0') : fracRaw.substring(0, 2),
  );
  return ((h * 3600) + (m * 60) + s) * 1000 + cs * 10;
}

/// 剥离 ASS 的 `{...}` 覆写块与 `\N`/`\n` 换行标记。
String cleanAssText(String input) => input
    .replaceAll(RegExp(r'\{[^}]*\}'), ' ')
    .replaceAll(RegExp(r'\\[Nn]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// SBV（YouTube 抓的旧格式）：`h:mm:ss.sss,h:mm:ss.sss` 一行 + 文本若干行。
Lyrics? parseSbv(String content) {
  final lines = content.replaceAll('\r\n', '\n').split('\n');
  final timeRegex = RegExp(
    r'^(\d{1,2}):(\d{2}):(\d{2})\.(\d{3})\s*,\s*(\d{1,2}):(\d{2}):(\d{2})\.(\d{3})',
  );
  final out = <LyricLine>[];

  int? pendingStart;
  final pendingText = <String>[];
  void flush() {
    if (pendingStart != null && pendingText.join(' ').trim().isNotEmpty) {
      out.add(
        LyricLine(
          timestamp: Duration(milliseconds: pendingStart!),
          text: pendingText.join(' ').trim(),
        ),
      );
    }
    pendingStart = null;
    pendingText.clear();
  }

  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) {
      flush();
      continue;
    }
    final match = timeRegex.firstMatch(line);
    if (match != null) {
      flush();
      final h = int.parse(match.group(1)!);
      final m = int.parse(match.group(2)!);
      final s = int.parse(match.group(3)!);
      pendingStart =
          ((h * 3600) + (m * 60) + s) * 1000 + int.parse(match.group(4)!);
    } else if (pendingStart != null) {
      pendingText.add(line);
    }
  }
  flush();

  if (out.isEmpty) return null;
  out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return Lyrics(lines: out);
}

/// TTML / DFXP：`<p begin="..." end="...">文本</p>`。
///
/// 时间支持 clock（`00:01:02.500`）与 offset（`62.5s` / `62500ms`）两种表达式。
Lyrics? parseTtml(String content) {
  final out = <LyricLine>[];
  final cueRegex = RegExp(
    r'<(p|span)\b[^>]*\bbegin\s*=\s*"([^"]+)"[^>]*>(.*?)</\1>',
    dotAll: true,
    caseSensitive: false,
  );
  for (final match in cueRegex.allMatches(content)) {
    final startMs = parseTtmlTime(match.group(2));
    final text = match
        .group(3)!
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (startMs != null && text.isNotEmpty) {
      out.add(
        LyricLine(
          timestamp: Duration(milliseconds: startMs),
          text: text,
        ),
      );
    }
  }
  if (out.isEmpty) return null;
  out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return Lyrics(lines: out);
}

/// TTML 时间表达式 → 毫秒。
int? parseTtmlTime(String? value) {
  final v = value?.trim() ?? '';
  if (v.isEmpty) return null;
  final clock = RegExp(
    r'^(\d{1,3}):(\d{1,2}):(\d{1,2})(?:[.](\d{1,3}))?$',
  ).firstMatch(v);
  if (clock != null) {
    final h = int.parse(clock.group(1)!);
    final m = int.parse(clock.group(2)!);
    final s = int.parse(clock.group(3)!);
    final ms = int.parse(
      (clock.group(4) ?? '0').padRight(3, '0').substring(0, 3),
    );
    return ((h * 3600) + (m * 60) + s) * 1000 + ms;
  }
  final offset = RegExp(r'^([\d.]+)(s|ms|h|m)$').firstMatch(v);
  if (offset != null) {
    final n = double.parse(offset.group(1)!);
    switch (offset.group(2)!) {
      case 'h':
        return (n * 3600 * 1000).round();
      case 'm':
        return (n * 60 * 1000).round();
      case 's':
        return (n * 1000).round();
      case 'ms':
        return n.round();
    }
  }
  return null;
}
