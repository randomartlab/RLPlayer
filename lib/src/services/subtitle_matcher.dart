/// 字幕/歌词与音轨的名字匹配（T-B06 的判定内核）。
///
/// 这份规则原先只存在于 `online_work_detail_screen.dart` 的私有方法里，
/// 而 `test/subtitle_matching_test.dart` 为了测它只好重写一份"顶层等价实现"
/// 并注释"与页面内逻辑同步维护"——两处各一份迟早判得不一样。
/// 字幕库要参与匹配（T-B08 优先级），必须共用一份，故抽到规则层。
///
/// 三层判定（顺序不可调换，第〇层是该站字幕命名的常态）：
/// - 第〇层：字幕名去掉字幕扩展后 == 音轨**完整名**（含音频扩展）。
///   例：`歌名.mp3.vtt` 对 `歌名.mp3`。
/// - 第一层：双方各自剥到内容基础名后精确相等。
///   例：`歌名.vtt` / `歌名.lrc` 对 `歌名.mp3` → 都是 `歌名`。
/// - 第二层：基础名再归一化（去空格/下划线/连字符/点/括号）后相等。
///   例：`歌名_01 (首刷).srt` 对 `歌名 01（首刷）.mp3`。
///
/// 全部为纯函数（无 IO、大小写不敏感），便于单测直接钉住。
library;

/// 音频扩展名（匹配用）。
///
/// **清单与原 `online_work_detail_screen` 私有实现逐字一致**，不含
/// `scan_rules.audioExtensions` 里的 `.aiff`/`.tak`：那两条一旦加进来，
/// `曲名.aiff` 的匹配基础名会从「曲名.aiff」变成「曲名」，现有已能匹配的
/// 字幕反而判不中（第〇层比的是完整名）。这属于匹配行为变更，不混在
/// "抽公共层"这种重构里做；要扩清单请单独一轮 + 真机回归。
const List<String> matchAudioExtensions = [
  '.mp3', '.wav', '.flac', '.m4a', '.aac', '.ogg', '.opus', '.wma',
  '.mp4', '.m4b',
];

/// 字幕/歌词扩展名（匹配用）。
///
/// 同样与 `online_work_detail_screen` 原清单逐字一致。刻意**不含** `.txt`
/// 与 `.lyric`：详情页与扫描引擎（`scan_rules.subtitleExtensions`）都不认
/// 这两种，若匹配层认了，就会出现"文件能进字幕库、却永远匹配不上音轨"的
/// 割裂状态。`subtitle_archive` 的可导入白名单以本清单为准，三处保持同源。
const List<String> matchSubtitleExtensions = [
  '.vtt', '.srt', '.lrc', '.ass', '.ssa', '.sbv', '.ttml',
];

/// 剥掉一层音频扩展（只剥一次；`歌名.mp3.mp3` 剩 `歌名.mp3`）。
String stripAudioExtension(String name) {
  final lower = name.toLowerCase();
  for (final ext in matchAudioExtensions) {
    if (lower.endsWith(ext)) return name.substring(0, name.length - ext.length);
  }
  return name;
}

/// 剥掉一层字幕扩展后再剥音频扩展 → 内容基础名。
///
/// 双层剥离是必需的：`歌名.mp3.lrc` 先去掉 `.lrc` 才露出 `.mp3`。
String stripSubtitleExtension(String name) {
  var out = name;
  final lower = out.toLowerCase();
  for (final ext in matchSubtitleExtensions) {
    if (lower.endsWith(ext)) {
      out = out.substring(0, out.length - ext.length);
      break;
    }
  }
  return stripAudioExtension(out);
}

/// 归一化模糊比较键：去掉空格/下划线/连字符/点/方括号/圆括号（含全角）。
String normalizeForMatching(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s_\-\.\[\]（）()]'), '');

/// 音轨的匹配基础名（供建索引用，与 [matchSubtitleFor] 同一套剥离）。
String audioMatchKey(String audioName) =>
    normalizeForMatching(stripAudioExtension(audioName));

/// 字幕文件的匹配基础名。
String subtitleMatchKey(String subtitleName) =>
    normalizeForMatching(stripSubtitleExtension(subtitleName));

/// 为音轨 [audioName] 在 [candidates] 中找字幕；无命中返回 null。
///
/// 泛型 + 取值函数：本地 [FileNode]、在线 `OnlineFileNode`、字幕库条目
/// 三套模型共用这一份判定。
T? matchSubtitleFor<T>(
  String audioName,
  List<T> candidates, {
  required String Function(T node) nameOf,
}) {
  final audioFull = audioName.toLowerCase();
  final audioBase = stripAudioExtension(audioFull).toLowerCase();
  // 与原页面实现保持一致：基础名为空 = 不匹配（哪怕第〇层可能撞上）。
  if (audioBase.isEmpty) return null;

  String lower(T node) => nameOf(node).toLowerCase();

  // 第〇层：字幕名去字幕扩展 == 音轨完整名（含音频扩展）。
  for (final candidate in candidates) {
    var name = lower(candidate);
    for (final ext in matchSubtitleExtensions) {
      if (name.endsWith(ext)) {
        name = name.substring(0, name.length - ext.length);
        break;
      }
    }
    if (audioFull.isNotEmpty && name == audioFull) return candidate;
  }

  // 第一层：双层剥离后精确相等。
  if (audioBase.isNotEmpty) {
    for (final candidate in candidates) {
      if (stripSubtitleExtension(lower(candidate)) == audioBase) {
        return candidate;
      }
    }
  }

  // 第二层：归一化后相等（大小写/空格/标点差异）。
  final audioNorm = normalizeForMatching(audioBase);
  if (audioNorm.isEmpty) return null;
  for (final candidate in candidates) {
    if (subtitleMatchKey(lower(candidate)) == audioNorm) return candidate;
  }
  return null;
}

/// 某文件名是否是可导入/可匹配的字幕或歌词文件（按扩展名）。
bool isSubtitleFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return matchSubtitleExtensions.contains(name.substring(dot).toLowerCase());
}
