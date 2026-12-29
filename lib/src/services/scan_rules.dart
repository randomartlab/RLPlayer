import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart' as charset;
import 'subtitle_matcher.dart';

/// 本地识别引擎的纯逻辑规则层（PRD §5.9）。
///
/// 全部为无 IO 的纯函数，便于单元测试；IO 部分见
/// `local_library_scanner.dart`。

/// RJ 号正则：RJ/BJ/VJ 前缀 + 6~8 位数字，不区分大小写（PRD 决策 5）。
final RegExp rjPattern = RegExp(r'(RJ|BJ|VJ)(\d{6,8})', caseSensitive: false);

/// 音频扩展名（PRD §5.9.2 + 实机反馈 2026-09-01：扩展常见格式）。
const Set<String> audioExtensions = {
  '.mp3', '.m4a', '.flac', '.wav', '.ogg', '.opus',
  '.aac', // 无损/有损常见（实机反馈）。
  '.wma',
  '.aiff',
  '.aif',
  '.m4b',
  '.tak',
};

/// 歌词 / 字幕扩展名。
///
/// 补齐 ASS/SSA（压制组字幕）、SBV（YouTube 抓取）、TTML（官方站点常给）：
/// 此前这些文件即便和音轨同名也不会被关联，用户看到的是"无字幕"。
const String lyricExtension = '.lrc';
const Set<String> subtitleExtensions = {
  '.vtt',
  '.srt',
  '.ass',
  '.ssa',
  '.sbv',
  '.ttml',
  '.lyric',
};

/// 封面图片扩展名。
const Set<String> imageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
};

/// 主文件夹自动识别（T-F09，移植 kikoflu `identifyMainFolder` 思路）。
///
/// 场景：文件树里真正放音频的常常是某个子目录（`AudioWorks/`、`MP3/`、`FLAC/`），
/// 其余是封面、说明 PDF、字幕。此前目录一律默认收起，用户每次都要点多两层
/// 才看到能播的轨道。规则：音轨最多的目录优先；并列时字幕多的优先；
/// 再并列取路径靠前者。返回 null = 音轨就在根层，不需要展开任何东西。
///
/// 输入用泛型 + 取值函数，避免和 `FileNode` / `OnlineFileNode` 两套模型耦合。
String? identifyMainFolderFrom<T>(
  List<T> nodes, {
  required bool Function(T node) isDirectory,
  required bool Function(T node) isAudio,
  required bool Function(T node) isSubtitle,
  required String Function(T node) parentPath,
}) {
  final audioCount = <String, int>{};
  final captionCount = <String, int>{};
  final firstSeen = <String, int>{};
  var order = 0;
  for (final node in nodes) {
    if (isDirectory(node)) continue;
    final dir = normalizeParentPath(parentPath(node));
    firstSeen.putIfAbsent(dir, () => order++);
    if (isAudio(node)) {
      audioCount[dir] = (audioCount[dir] ?? 0) + 1;
    } else if (isSubtitle(node)) {
      captionCount[dir] = (captionCount[dir] ?? 0) + 1;
    }
  }
  if (audioCount.isEmpty) return null;
  final ranked = audioCount.entries.toList()
    ..sort((a, b) {
      final byAudio = b.value.compareTo(a.value);
      if (byAudio != 0) return byAudio;
      final byCaption = (captionCount[b.key] ?? 0).compareTo(
        captionCount[a.key] ?? 0,
      );
      if (byCaption != 0) return byCaption;
      // 显式按首次出现顺序决胜：Dart 的 List.sort 不保证稳定，
      // 不能依赖"并列时保留原序"。
      return (firstSeen[a.key] ?? 0).compareTo(firstSeen[b.key] ?? 0);
    });
  final best = ranked.first.key;
  // 音轨就在根层 → 无需展开。
  if (best.isEmpty) return null;
  return best;
}

/// 历史数据兼容：parent_path 为 '.'（M2–M5 期间扫描产物）等价于根。
String normalizeParentPath(String parentPath) =>
    (parentPath.isEmpty || parentPath == '.') ? '' : parentPath;

/// 某目录路径的祖先链（自顶向下），用于逐层展开。
List<String> expandChainOf(String dirPath) {
  if (dirPath.isEmpty) return const [];
  final out = <String>[];
  var prefix = '';
  for (final segment in dirPath.split('/')) {
    prefix = prefix.isEmpty ? segment : '$prefix/$segment';
    out.add(prefix);
  }
  return out;
}

/// metadata.json 候选文件名（Kikoeru 导出格式为主，PRD 决策 7）。
const Set<String> metadataFileNames = {
  'metadata.json',
  'work_metadata.json',
  'work.json',
  'work_info.json',
};

/// 封面优先命中的关键词（中英日，不区分大小写；PRD §5.9.2 优先级 1）。
/// 用户确认（2026-09-01）：优先识别名字带「封面」或相关字样的图片。
/// 匹配两级：基础名精确等于关键词 > 基础名包含关键词（如 封面1.png /
/// cover_02.jpg / 表紙.jpg）。
const Set<String> coverKeywords = {
  // 英文（KikoFlu _coverBaseNames 全集）。
  'cover', 'folder', 'front', 'main', 'poster', 'thumbnail',
  // 中文。
  '封面',
  // 日文（音声作品常见命名）。
  'カバー', '表紙', '表纸',
};

/// 兼容旧引用。
const Set<String> coverBaseNames = coverKeywords;

/// 小文件过滤阈值（PRD §5.9.2：体积 < 100KB 且时长 < 10s 默认过滤）。
const int tinyAudioSizeLimit = 100 * 1024;
const int tinyAudioDurationLimitSeconds = 10;

/// 从文件夹/文件名解析 RJ 信息。
class RjInfo {
  const RjInfo({required this.code, required this.title});

  /// 标准化编号，如 "RJ123456"（前缀大写）。
  final String code;

  /// 编号之外的文字（去除分隔符后），为空则调用方应回退到完整文件夹名。
  final String title;
}

/// 从名称解析 RJ 号与标题候选；无 RJ 返回 null（表层优先，PRD 决策 5）。
RjInfo? parseRjInfo(String name) {
  final match = rjPattern.firstMatch(name);
  if (match == null) return null;

  final code = '${match.group(1)!.toUpperCase()}${match.group(2)}';
  // 编号之外的部分作为标题候选（去首尾空白/连字符/下划线，保留括号等语义字符）。
  var title = (name.substring(0, match.start) + name.substring(match.end))
      .trim();
  title = title.replaceAll(RegExp(r'^[\s_\-]+|[\s_\-]+$'), '');
  return RjInfo(code: code, title: title);
}

enum FileClass { audio, lyric, subtitle, image, metadata, video, other }

/// 视频文件扩展名（视频音声作品入库，2026-09-05）。
const videoExtensions = <String>{
  '.mp4',
  '.m4v',
  '.mkv',
  '.webm',
  '.mov',
  '.avi',
  '.wmv',
  '.flv',
  '.ts',
  '.m2ts',
  '.3gp',
  '.ogv',
  '.mpg',
  '.mpeg',
};

/// 文件分类（按扩展名；隐藏文件调用方自行过滤）。
FileClass classifyFile(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final ext = dot >= 0 ? fileName.substring(dot).toLowerCase() : '';
  if (audioExtensions.contains(ext)) return FileClass.audio;
  if (videoExtensions.contains(ext)) return FileClass.video;
  if (ext == lyricExtension) return FileClass.lyric;
  if (subtitleExtensions.contains(ext)) return FileClass.subtitle;
  if (imageExtensions.contains(ext)) return FileClass.image;
  if (metadataFileNames.contains(fileName.toLowerCase())) {
    return FileClass.metadata;
  }
  return FileClass.other;
}

/// 隐藏文件/文件夹与下载中临时文件跳过（PRD §5.9.2）。
bool isHiddenEntry(String name) =>
    name.startsWith('.') || name.endsWith('.downloading');

/// 小音轨过滤：体积 < 100KB 且（已知时长 < 10s）（PRD §5.9.2，可关闭防误杀）。
bool isTinyAudio(int sizeBytes, int? durationSeconds) {
  if (sizeBytes >= tinyAudioSizeLimit) return false;
  if (durationSeconds == null) return false; // 时长未知时不过滤（保守）
  return durationSeconds < tinyAudioDurationLimitSeconds;
}

/// 音轨行显示名：去扩展名。
String trackDisplayName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.substring(0, dot) : fileName;
}

/// 数字感知自然排序：track2 < track10（PRD §5.9.2 文件树默认排序）。
int compareNatural(String a, String b) {
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    final aDigit = ca >= 0x30 && ca <= 0x39;
    final bDigit = cb >= 0x30 && cb <= 0x39;

    if (aDigit && bDigit) {
      // 抽取两段完整数字串做数值比较。
      var ai = i;
      while (ai < a.length &&
          a.codeUnitAt(ai) >= 0x30 &&
          a.codeUnitAt(ai) <= 0x39) {
        ai++;
      }
      var bj = j;
      while (bj < b.length &&
          b.codeUnitAt(bj) >= 0x30 &&
          b.codeUnitAt(bj) <= 0x39) {
        bj++;
      }
      final na = a.substring(i, ai);
      final nb = b.substring(j, bj);
      final lenCompare = na.length.compareTo(nb.length);
      if (lenCompare != 0) return lenCompare;
      final valueCompare = na.compareTo(nb);
      if (valueCompare != 0) return valueCompare;
      i = ai;
      j = bj;
    } else {
      if (ca != cb) return ca.compareTo(cb);
      i++;
      j++;
    }
  }
  return (a.length - i).compareTo(b.length - j);
}

/// 音轨-歌词/字幕同名自动关联（PRD §5.9.2）。
///
/// 输入同一目录内的音频名与歌词/字幕名（均含扩展名），
/// 返回 音频名 → 关联文件名 的映射：
/// 使用统一基础名与路径候选排序，唯一数量不构成关联依据。
Map<String, String> associateSameName(
  List<String> audioFileNames,
  List<String> sidecarFileNames,
) {
  final result = <String, String>{};
  if (audioFileNames.isEmpty || sidecarFileNames.isEmpty) return result;

  // 第一优先：完全同名。
  for (final audio in audioFileNames) {
    final sidecar = matchSubtitlePath(
      audio,
      sidecarFileNames,
      pathOf: (s) => s,
      audioPaths: audioFileNames,
    );
    if (sidecar != null) {
      result[audio] = sidecar;
    }
  }

  // A one-track folder can still hold an unrelated readme or another edit's
  // caption. Count alone is never evidence of content identity.
  return result;
}

/// 封面候选（供 5 级降级链挑选，PRD §5.9.2）。
class CoverCandidate {
  const CoverCandidate({
    required this.relativePath,
    required this.absolutePath,
    required this.baseName,
    required this.sizeBytes,
    required this.depth,
    required this.sameNameAsAudio,
  });

  final String relativePath;
  final String absolutePath;
  final String baseName; // 小写
  final int sizeBytes;
  final int depth; // 0 = 作品文件夹顶层
  final bool sameNameAsAudio; // 与任一音频同名（01.mp3 ↔ 01.jpg）
}

/// 从候选图片中选出本地封面（优先级 1→3）。
///
/// 1. 名为 cover / folder 的图片（顶层优先，按深度）；
/// 2. 与任一音频同名的图片；
/// 3. 最大字节数的图片（启发式：封面通常远大于缩略图）。
///
/// 返回 null 表示无本地图片文件 → 调用方继续走内嵌封面（4）/占位（5）。
String? pickLocalCover(List<CoverCandidate> candidates) {
  if (candidates.isEmpty) return null;
  // 剔除损坏图（魔数校验，2026-09-02：实机反馈封面不显示的一类根因
  // 是扩展名正确但内容损坏/伪装，解码失败回退占位）。
  final valid = candidates.where((c) => _hasImageMagic(c.absolutePath)).toList()
    ..sort(_coverPriorityCompare);
  if (valid.isNotEmpty) return valid.first.absolutePath;
  return null;
}

/// 图片魔数校验（JPEG/PNG/GIF/BMP/WEBP）。
///
/// 只读文件头 16 字节——实机反馈 2026-09-02：扫描卡死且无法取消
/// 的根因之一是全文件 readAsBytesSync（伪装图片的大文件同步阻塞，
/// 无法响应 cancel）。
bool _hasImageMagic(String path) {
  RandomAccessFile? raf;
  try {
    raf = File(path).openSync();
    final bytes = raf.readSync(16);
    if (bytes.length < 12) return false;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) return true; // JPEG
    if (bytes[0] == 0x89 && bytes[1] == 0x50) return true; // PNG
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46)
      return true; // GIF
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) return true; // BMP
    if (bytes.length > 12 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50)
      return true; // WEBP（RIFF....WEBP）
    return false;
  } catch (_) {
    return false;
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}

/// 封面优先级比较（关键词精确 > 关键词包含 > 同名 > 大小；同级浅层优先）。
int _coverPriorityCompare(CoverCandidate a, CoverCandidate b) {
  int level(CoverCandidate c) {
    if (coverKeywords.contains(c.baseName)) return 0;
    if (coverKeywords.any((kw) => c.baseName.contains(kw))) return 1;
    if (c.sameNameAsAudio) return 2;
    return 3;
  }

  final la = level(a), lb = level(b);
  if (la != lb) return la.compareTo(lb);
  final depth = a.depth.compareTo(b.depth);
  if (depth != 0) return depth;
  // 同级：关键词级取大图，其余取大图。
  return b.sizeBytes.compareTo(a.sizeBytes);
}

/// 文本编码嗅探：带 BOM 的 UTF-16 → UTF-8 → Shift-JIS / GBK 评分选优。
///
/// 返回解码后的文本；无法产出有效文本时返回 null，
/// 调用方标记"编码未知"。
String? decodeTextWithFallback(List<int> bytes) {
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xff && bytes[1] == 0xfe) ||
          (bytes[0] == 0xfe && bytes[1] == 0xff))) {
    if (bytes.length.isOdd) return null;
    final little = bytes[0] == 0xff;
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2)
        little
            ? bytes[i] | (bytes[i + 1] << 8)
            : (bytes[i] << 8) | bytes[i + 1],
    ]);
  }
  // 1. 严格 UTF-8。
  try {
    return utf8.decode(bytes);
  } on FormatException {
    // 不是合法 UTF-8，继续。
  }

  // 2. Shift-JIS / GBK 双解码后评分选优。
  //
  // 无法仅靠"能否解码"区分两者（码位高度重叠）：Shift-JIS 会把 GBK 文本
  // 解成半角片假名乱码，GBK 会把日文解成无关汉字。评分依据：
  // - 日文文本几乎必含假名（平/片假名加分）；
  // - 中文文本几乎不含半角片假名（强减分）；
  // - CJK 统一表意文字作基础分。
  final candidates = <String>[];
  for (final decode in [_shiftJisDecode, _gbkDecode]) {
    try {
      final text = decode(bytes);
      if (text.isNotEmpty && _replacementRatio(text) <= 0.05) {
        candidates.add(text);
      }
    } catch (_) {
      // 当前编码解码失败，跳过。
    }
  }
  if (candidates.isEmpty) return null;
  if (candidates.length == 1) return candidates.first;

  candidates.sort((a, b) => _cjkScore(b).compareTo(_cjkScore(a)));
  return candidates.first;
}

double _replacementRatio(String text) {
  if (text.isEmpty) return 0;
  var replacements = 0;
  for (final rune in text.runes) {
    if (rune == 0xFFFD) replacements++;
  }
  return replacements / text.runes.length;
}

int _cjkScore(String text) {
  var score = 0;
  for (final rune in text.runes) {
    if (rune >= 0x3040 && rune <= 0x30FF) {
      score += 2; // 平假名 / 片假名（日文特征）
    } else if (rune >= 0x4E00 && rune <= 0x9FFF) {
      score += 1; // CJK 统一表意文字
    } else if (rune >= 0xFF61 && rune <= 0xFF9F) {
      score -= 5; // 半角片假名（GBK 文本被 Shift-JIS 误解的典型乱码）
    }
  }
  return score;
}

String _shiftJisDecode(List<int> bytes) {
  return const charset.ShiftJISCodec().decode(bytes);
}

String _gbkDecode(List<int> bytes) {
  return const charset.GbkCodec().decode(bytes);
}
