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
/// 与扫描器支持的格式对齐。完整文件名精确匹配始终优先。
const List<String> matchAudioExtensions = [
  '.mp3',
  '.wav',
  '.flac',
  '.m4a',
  '.aac',
  '.ogg',
  '.opus',
  '.wma',
  '.mp4',
  '.m4b',
  '.aiff',
  '.aif',
  '.tak',
];

/// 字幕/歌词扩展名（匹配用）。
///
/// TXT 只在导入器验证确有时间轴后进入字幕库，不能仅凭扩展名收录说明文档。
const List<String> matchSubtitleExtensions = [
  '.vtt',
  '.srt',
  '.lrc',
  '.ass',
  '.ssa',
  '.sbv',
  '.ttml',
  '.lyric',
];

/// TXT is only a candidate: its contents must contain a usable time axis.
const List<String> subtitleCandidateExtensions = [
  ...matchSubtitleExtensions,
  '.txt',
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

/// 版本标注词：音质/格式/音效差异（含“无音效”“只有音效”等不同写法的同义变体）。
/// 只在独立词边界匹配，避免误伤 wave、seaside、nosegay 这类英文单词。
const String kVersionTagWords =
    '効果音無し|効果音なし|効果音付き|効果音有り|効果音あり|'
    '無効果音|无效果音|無音效|无音效|有音效|有無音效|'
    'no[_ -]?se|with[_ -]?se|se[_ -]?off|se[_ -]?on|'
    'seなし|se無し|se有り|seあり|se付き|se入り|se无|se有|无se|無se|'
    'nose|'
    '高音質|高音质|無損|无损|ロスレス|lossless|lossy|hires|ハイレゾ|'
    '密着度低め|反響ver|'
    'mp3|wav|flac|m4a|aac|ogg|opus|wma|ape|tak|mka|alac|aiff|aif|dsd';

final RegExp _versionTagRegExp = RegExp(
  '(?<![a-z0-9])(?:$kVersionTagWords)(?:\\s*(?:版|盘|盤|ver\\.?\\s*\\d*))?(?![a-z0-9])',
  caseSensitive: false,
);
final RegExp _bareVersionRegExp = RegExp(
  r'(?<![a-z0-9])(?:版|ver\.?\d*)(?![a-z0-9])',
  caseSensitive: false,
);

/// 把版本标注词从比较用字符串里剥掉（不改显示名）。
///
/// `Track1.案内SEなし` → `track1.案内`、`(NOSE)title1` → `title1`、
/// `02_WAV版` → `02_`。只用于匹配比较，绝不用于展示或落库。
String normalizeVersionTag(String text) {
  var out = _widthFold(text).toLowerCase();
  out = out.replaceAll(_versionTagRegExp, ' ');
  out = out.replaceAll(_bareVersionRegExp, ' ');
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _versionStripped(String stem) => normalizeVersionTag(stem);

/// 归一化模糊比较键：去掉空格/下划线/连字符/点/方括号/圆括号（含全角）。
String _widthFold(String name) => String.fromCharCodes(
  name.runes.map(
    (r) => r >= 0xff01 && r <= 0xff5e
        ? r - 0xfee0
        : r == 0x3000
        ? 0x20
        : r,
  ),
);

String normalizeForMatching(String name) =>
    _widthFold(name).toLowerCase().replaceAll(
      RegExp(
        r'[\s_\-\.\[\]（）()【】「」『』—–·・:：,，、。!！?？~～〜…♪♫♡♥❤☆★\u200B-\u200D\uFEFF]',
      ),
      '',
    );

String _baseName(String value) =>
    _widthFold(value.replaceAll(r'\', '/').split('/').last).trim();

// Strip only known trailing language annotations, never arbitrary title words.
final _languageSuffix = RegExp(
  r'(?:[\s._\-\[(【]+(zh[-_ ]?(?:cn|tw|hans|hant)|chs|cht|简体|簡體|繁体|繁體|简中|繁中|中文|日文|jpn|eng|ja|jp|en|简体中文|簡體中文|繁体中文|繁體中文)[\])】\s]*)$',
  caseSensitive: false,
);
String _withoutLanguage(String value) =>
    value.replaceFirst(_languageSuffix, '').trim();
String? _languageOf(String value) {
  final suffix = _languageSuffix.firstMatch(value)?.group(1)?.toLowerCase();
  if (suffix == null) return null;
  if (RegExp(r'cn|hans|chs|简|簡').hasMatch(suffix)) return 'zh-hans';
  if (RegExp(r'tw|hant|cht|繁').hasMatch(suffix)) return 'zh-hant';
  if (RegExp(r'ja|jp|日').hasMatch(suffix)) return 'ja';
  if (RegExp(r'en').hasMatch(suffix)) return 'en';
  return 'zh';
}

String _audioStem(String name) => stripAudioExtension(_baseName(name));
String _captionStem(String name) {
  final base = _baseName(name);
  final lower = base.toLowerCase();
  var out = base;
  for (final ext in subtitleCandidateExtensions) {
    if (lower.endsWith(ext)) {
      out = base.substring(0, base.length - ext.length);
      break;
    }
  }
  // Language can follow the audio extension: title.wav.zh-CN.lrc.
  return _withoutLanguage(stripAudioExtension(_withoutLanguage(out)));
}

/// 音轨的匹配基础名（供建索引用，与 [matchSubtitleFor] 同一套剥离）。
String audioMatchKey(String audioName) =>
    normalizeForMatching(_versionStripped(_audioStem(audioName)));

/// 字幕文件的匹配基础名。
String subtitleMatchKey(String subtitleName) =>
    normalizeForMatching(_versionStripped(_captionStem(subtitleName)));

Set<String> audioMatchKeys(String name) => {
  audioMatchKey(name),
  normalizeForMatching(
    _withoutLanguage(_versionStripped(_audioStem(name))),
  ),
}..remove('');

int subtitleMatchRank(String audioName, String captionName) {
  final audio = _baseName(audioName).toLowerCase();
  final caption = _baseName(captionName).toLowerCase();
  if (audio.isEmpty ||
      _audioStem(audio).isEmpty ||
      !isSubtitleCandidateFileName(caption))
    return 0;
  var withoutExt = caption;
  for (final ext in subtitleCandidateExtensions) {
    if (caption.endsWith(ext)) {
      withoutExt = caption.substring(0, caption.length - ext.length);
      break;
    }
  }
  final audioLanguage = _languageOf(_audioStem(audio));
  final captionLanguage =
      _languageOf(withoutExt) ?? _languageOf(stripAudioExtension(withoutExt));
  // Spoken-language variants are not translation labels to erase on audio.
  if (audioLanguage != null && audioLanguage != captionLanguage) return 0;
  if (withoutExt == audio) return 4;
  final a = _audioStem(audio).toLowerCase(),
      b = _captionStem(caption).toLowerCase();
  if (a.isNotEmpty && a == b) return 3;
  // 版本词（SEなし/(NOSE)/WAV版…）剥掉后再比：同一个内容的不同混音/格式版本。
  final aTag = _versionStripped(a), bTag = _versionStripped(b);
  if (aTag.isNotEmpty && aTag == bTag) return 3;
  if (aTag.isNotEmpty &&
      normalizeForMatching(aTag) == normalizeForMatching(bTag)) {
    return 2;
  }
  final looseAudio = normalizeForMatching(_withoutLanguage(aTag));
  final looseCaption = normalizeForMatching(_withoutLanguage(bTag));
  return looseAudio.isNotEmpty && looseAudio == looseCaption ? 1 : 0;
}

/// 只有音效/无人声的轨道永不配歌词。命中以下任何一个标记即拒。
bool isSfxOnlyAudioPath(String path) {
  final p = _widthFold(path).toLowerCase();
  return RegExp(
    r'sfx[ _-]?only|sfxのみ|只有音效|只有音效|只有音效|無人聲|无人声|人声なし|人聲なし|'
    r'off[ _-]?vocal|instrumental|カラオケ|offvocal',
  ).hasMatch(p);
}

/// 为音轨 [audioName] 在 [candidates] 中找字幕；无命中返回 null。
///
/// 泛型 + 取值函数：本地 [FileNode]、在线 `OnlineFileNode`、字幕库条目
/// 三套模型共用这一份判定。
T? matchSubtitleFor<T>(
  String audioName,
  List<T> candidates, {
  required String Function(T node) nameOf,
}) {
  T? best;
  var bestRank = 0;
  for (final candidate in candidates) {
    final rank = subtitleMatchRank(audioName, nameOf(candidate));
    if (rank > bestRank) {
      best = candidate;
      bestRank = rank;
    }
  }
  return best;
}

/// Ordered compatible captions, shared by availability badges and playback.
/// Pure codec folders are copies of the same content; disc/language/edit
/// folders remain significant. Never strip arbitrary annotations or numbers.
List<T> subtitlePathCandidates<T>(
  String audioPath,
  List<T> captions, {
  required String Function(T) pathOf,
  String Function(T)? nameOf,
  required Iterable<String> audioPaths,
  bool allowNumberedAlignment = false,
}) {
  if (isSfxOnlyAudioPath(audioPath)) return [];
  final matching = captions
      .where(
        (c) => subtitleMatchRank(audioPath, nameOf?.call(c) ?? pathOf(c)) > 0,
      )
      .toList();
  if (matching.isEmpty) {
    final numbered = allowNumberedAlignment
        ? _numberedLibraryCandidates(
            audioPath,
            captions,
            pathOf: pathOf,
            nameOf: nameOf,
            audioPaths: audioPaths,
          )
        : <T>[];
    if (numbered.isNotEmpty) return numbered;
    // 第三档：受控模糊（仅同目录身份、同编号、相似度过阈值且候选唯一）。
    return _fuzzyLibraryCandidates(
      audioPath,
      captions,
      pathOf: pathOf,
      nameOf: nameOf,
    );
  }
  final sameDir = matching
      .where((c) => _subtitleDirectoryRank(audioPath, pathOf(c)) > 0)
      .toList();
  if (sameDir.isEmpty) {
    final key = audioMatchKey(audioPath);
    final directories = <String>{
      _contentIdentity(audioPath),
      ...audioPaths
          .where((a) => audioMatchKey(a) == key && !isSfxOnlyAudioPath(a))
          .map(_contentIdentity),
    };
    if (directories.length > 1) return [];
  }
  final compatible = (sameDir.isEmpty ? matching : sameDir)
      .where((c) => _variantCompatible(audioPath, pathOf(c)))
      .toList();
  final ordered = compatible.indexed.toList()
    ..sort((a, b) {
      final directory = _subtitleDirectoryRank(
        audioPath,
        pathOf(b.$2),
      ).compareTo(_subtitleDirectoryRank(audioPath, pathOf(a.$2)));
      if (directory != 0) return directory;
      // A plain script named audio.wav.txt must not hide a real VTT timeline.
      final text = _isTxt(
        nameOf?.call(a.$2) ?? pathOf(a.$2),
      ).compareTo(_isTxt(nameOf?.call(b.$2) ?? pathOf(b.$2)));
      if (text != 0) return text;
      final name =
          subtitleMatchRank(
            audioPath,
            nameOf?.call(b.$2) ?? pathOf(b.$2),
          ).compareTo(
            subtitleMatchRank(audioPath, nameOf?.call(a.$2) ?? pathOf(a.$2)),
          );
      if (name != 0) return name;
      // Preserve explicit user-preferred ordering from the subtitle index.
      return a.$1.compareTo(b.$1);
    });
  return ordered.map((e) => e.$2).toList();
}

/// L4 编号整体偏移候选（仅作人工确认的建议，绝不自动应用）。
///
/// 条件：两侧编号各自唯一、数量相等且 ≥2、按编号排序后两套整体相差同一个
/// 非零整数（如音轨 0章~6章 ↔ 字幕 1.~7.，差 1）。任一条件不满足返回空。
/// 返回「音轨路径 → 字幕条目」的对应表；顺序按音轨编号升序。
Map<String, T> subtitleNumberShiftSuggestions<T>(
  List<String> audioPaths,
  List<T> captions, {
  required String Function(T) pathOf,
  String Function(T)? nameOf,
}) {
  final audio = <String, int>{};
  final usedNumbers = <int>{};
  for (final path in audioPaths) {
    if (isSfxOnlyAudioPath(path)) continue;
    final n = _parseTrackNumber(_trackNumber(_audioStem(path)));
    if (n == null || !usedNumbers.add(n)) return const {};
    audio[path] = n;
  }
  final captionByNumber = <int, T>{};
  for (final caption in captions) {
    final name = nameOf?.call(caption) ?? pathOf(caption);
    if (!isSubtitleCandidateFileName(name)) continue;
    final n = _parseTrackNumber(_trackNumber(_captionStem(name)));
    if (n == null || captionByNumber.containsKey(n)) continue;
    captionByNumber[n] = caption;
  }
  if (audio.length < 2 || audio.length != captionByNumber.length) {
    return const {};
  }
  final audioNumbers = audio.values.toList()..sort();
  final captionNumbers = captionByNumber.keys.toList()..sort();
  final shift = audioNumbers.first - captionNumbers.first;
  if (shift == 0) return const {};
  for (var i = 0; i < audioNumbers.length; i++) {
    if (audioNumbers[i] - captionNumbers[i] != shift) return const {};
  }
  // 等差数列才认：两边都是同一公差的等差序列（章号/轨道号连续）。
  final audioStep = audioNumbers.length > 1
      ? audioNumbers[1] - audioNumbers[0]
      : 1;
  final captionStep = captionNumbers.length > 1
      ? captionNumbers[1] - captionNumbers[0]
      : 1;
  if (audioStep != captionStep || audioStep <= 0) return const {};
  for (var i = 1; i < audioNumbers.length; i++) {
    if (audioNumbers[i] - audioNumbers[i - 1] != audioStep) return const {};
    if (captionNumbers[i] - captionNumbers[i - 1] != captionStep) return const {};
  }
  final orderedAudio = audio.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  return {
    for (final e in orderedAudio) e.key: captionByNumber[e.value - shift]!,
  };
}

int? _parseTrackNumber(String? value) {
  if (value == null) return null;
  final main = value.split('.').first;
  return int.tryParse(main);
}

/// Prefer corresponding directories, allowing format copies to share captions.
T? matchSubtitlePath<T>(
  String audioPath,
  List<T> captions, {
  required String Function(T) pathOf,
  String Function(T)? nameOf,
  required Iterable<String> audioPaths,
  bool allowNumberedAlignment = false,
}) => subtitlePathCandidates(
  audioPath,
  captions,
  pathOf: pathOf,
  nameOf: nameOf,
  audioPaths: audioPaths,
  allowNumberedAlignment: allowNumberedAlignment,
).firstOrNull;

/// Only a work-scoped library may align translated titles by a complete track
/// sequence. Never use this for arbitrary sidecars/server files. Two or more
/// distinct tracks, equal number sets and unambiguous titles on both sides are
/// required; the position in a sorted list is never used as evidence.
List<T> _numberedLibraryCandidates<T>(
  String audioPath,
  List<T> captions, {
  required String Function(T) pathOf,
  String Function(T)? nameOf,
  required Iterable<String> audioPaths,
}) {
  final number = _trackNumber(_audioStem(audioPath));
  if (number == null) return [];
  final directory = _contentIdentity(audioPath);
  final audioNumbers = <String, Set<String>>{};
  for (final path in {...audioPaths, audioPath}) {
    if (_contentIdentity(path) != directory) continue;
    if (isSfxOnlyAudioPath(path)) continue;
    final n = _trackNumber(_audioStem(path));
    if (n == null) continue;
    audioNumbers.putIfAbsent(n, () => {}).add(audioMatchKey(path));
  }
  if (audioNumbers.length < 2 || audioNumbers.values.any((v) => v.length > 1)) {
    return [];
  }
  final groups = <String, List<T>>{};
  for (final caption in captions) {
    final path = pathOf(caption);
    if (!_variantCompatible(audioPath, path)) continue;
    final name = nameOf?.call(caption) ?? path;
    if (!isSubtitleCandidateFileName(name) ||
        _trackNumber(_captionStem(name)) == null) {
      continue;
    }
    groups.putIfAbsent(_contentIdentity(path), () => []).add(caption);
  }
  final eligible = <String, List<T>>{};
  for (final group in groups.entries) {
    final numbers = <String, Set<String>>{};
    for (final caption in group.value) {
      final name = nameOf?.call(caption) ?? pathOf(caption);
      numbers
          .putIfAbsent(_trackNumber(_captionStem(name))!, () => {})
          .add(subtitleMatchKey(name));
    }
    if (numbers.length != audioNumbers.length ||
        !numbers.keys.every(audioNumbers.containsKey) ||
        numbers.values.any((v) => v.length > 1)) {
      continue;
    }
    // A filename's explicit spoken-language or edit suffix cannot be erased
    // merely because the two directories have the same numbered sequence.
    final target = group.value.where((c) {
      final name = nameOf?.call(c) ?? pathOf(c);
      return _trackNumber(_captionStem(name)) == number &&
          (_languageOf(_audioStem(audioPath)) == null ||
              _languageOf(_audioStem(audioPath)) == _captionLanguage(name));
    }).toList();
    if (target.isNotEmpty) eligible[group.key] = target;
  }
  final direct = eligible[directory];
  if (direct != null) return direct;
  // Distinct discs or generic A/B folders are not interchangeable, even if
  // only one of those folders happens to be in a partial playback queue.
  if (eligible.length != 1) return [];
  final only = eligible.entries.single;
  if (directory.isNotEmpty && only.key.isNotEmpty && directory != only.key) {
    return [];
  }
  if (audioPaths.any(
    (path) =>
        !isSfxOnlyAudioPath(path) &&
        _contentIdentity(path) != directory &&
        audioNumbers.containsKey(_trackNumber(_audioStem(path))),
  )) {
    return [];
  }
  return only.value;
}

/// 受控模糊档（最后手段）：仅当名字归一后仍不等时使用。
/// 必须同目录身份、同曲目编号、通过版本兼容检查，且相似度达到阈值
/// （规范串长 <10 用 0.9，≥10 用 0.85）、唯一候选。不覆盖精确匹配。
List<T> _fuzzyLibraryCandidates<T>(
  String audioPath,
  List<T> captions, {
  required String Function(T) pathOf,
  String Function(T)? nameOf,
}) {
  final number = _trackNumber(_audioStem(audioPath));
  if (number == null) return [];
  final directory = _contentIdentity(audioPath);
  final key = audioMatchKey(audioPath);
  if (key.isEmpty) return [];
  final threshold = key.length < 10 ? 0.9 : 0.85;
  final hits = <T>[];
  final keys = <String>{};
  for (final caption in captions) {
    final path = pathOf(caption);
    if (isSfxOnlyAudioPath(path)) continue;
    if (_contentIdentity(path) != directory) continue;
    if (!_variantCompatible(audioPath, path)) continue;
    final name = nameOf?.call(caption) ?? path;
    if (!isSubtitleCandidateFileName(name)) continue;
    if (_trackNumber(_captionStem(name)) != number) continue;
    final candidateKey = subtitleMatchKey(name);
    if (candidateKey.isEmpty || candidateKey == key) continue;
    final longest = candidateKey.length > key.length
        ? candidateKey.length
        : key.length;
    final similarity = 1 - _levenshteinDistance(key, candidateKey) / longest;
    if (similarity + 1e-9 >= threshold) {
      hits.add(caption);
      keys.add(candidateKey);
    }
  }
  return keys.length == 1 ? hits : [];
}

int _levenshteinDistance(String a, String b) {
  final ra = a.runes.toList(), rb = b.runes.toList();
  if (ra.isEmpty) return rb.length;
  if (rb.isEmpty) return ra.length;
  var previous = List<int>.generate(rb.length + 1, (i) => i);
  for (var i = 0; i < ra.length; i++) {
    final current = List<int>.filled(rb.length + 1, 0);
    current[0] = i + 1;
    for (var j = 0; j < rb.length; j++) {
      final cost = ra[i] == rb[j] ? 0 : 1;
      var best = previous[j + 1] + 1;
      if (current[j] + 1 < best) best = current[j] + 1;
      if (previous[j] + cost < best) best = previous[j] + cost;
      current[j + 1] = best;
    }
    previous = current;
  }
  return previous[rb.length];
}

String? _captionLanguage(String name) {
  var stem = _baseName(name);
  for (final ext in subtitleCandidateExtensions) {
    if (stem.toLowerCase().endsWith(ext)) {
      stem = stem.substring(0, stem.length - ext.length);
      break;
    }
  }
  return _languageOf(stem) ?? _languageOf(stripAudioExtension(stem));
}

String? _trackNumber(String stem) {
  final value = _widthFold(stem).trim().replaceFirst(
    RegExp(r'^\[?(?:RJ|BJ|VJ)\d+\]?[\s._\-]*', caseSensitive: false),
    '',
  );
  final match = RegExp(
    r'^(?:(?:track|tr|chapter|ch|トラック|第)[\s._\-]*)?(\d{1,3})(?!\d)(?:[.\-](\d{1,2})(?!\d))?(?:[\s._\-:、話章曲]|$)',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) return null;
  return '${int.parse(match[1]!)}${match[2] == null ? '' : '.${int.parse(match[2]!)}'}';
}

String _subtitleParent(String path) {
  final parts = _widthFold(path).toLowerCase().replaceAll(r'\', '/').split('/');
  final work = parts.lastIndexWhere(
    (s) => RegExp(r'(?:^|[\s\[【_(（-])(?:rj|bj|vj)\d+(?!\d)').hasMatch(s),
  );
  final relative = work < 0 ? parts : parts.sublist(work + 1);
  return relative.take(relative.isEmpty ? 0 : relative.length - 1).join('/');
}

const Set<String> _noiseSubtitleSegments = {
  '字幕',
  '歌词',
  '歌詞',
  'subtitles',
  'subtitle',
  'lyrics',
  'lyric',
  'lrc',
  'vtt',
  'srt',
  'ass',
  '音频',
  '音頻',
  '音声',
  '音聲',
  'audio',
  'subs',
};

/// 目录身份：把版本目录（`01_WAV`/`02_MP3`/`03_SEなし`/`WAV版`/`本編`/`(NOSE)`…）
/// 折叠掉后剩下的“实质目录”。纯转码/纯版本目录身份为空串，表示同一内容。
/// 保留 DiscA、特典、语言名等真正区分内容的目录。
String _contentIdentity(String path) {
  final parts = _subtitleParent(path)
      .split('/')
      .map((part) => _widthFold(part).trim().toLowerCase())
      .where((part) => !_noiseSubtitleSegments.contains(part))
      .map(_identityPart)
      .where((part) => part.isNotEmpty);
  return parts.join('/');
}

String _identityPart(String raw) {
  var part = raw;
  if (part.isEmpty) return '';
  // 前缀编号：01_WAV、02 MP3、03-SEなし。
  // 前缀编号有的带分隔（01_WAV）有的直接连写（02効果音無し），统一剥掉。
  part = part.replaceFirst(RegExp(r'^\d{1,3}[\s._\-]*'), '');
  part = normalizeVersionTag(part);
  // 版本词剥掉后只剩 本編/通常版 之类无区分力的词 → 视为中性。
  final compact = part.replaceAll(
    RegExp(r'[\s_\-\.\[\]()【】（）「」『』<>《》,，、+]'),
    '',
  );
  if (compact.isEmpty ||
      const {
        '本编',
        '本編',
        '本篇',
        'main',
        '通常',
        '通常版',
        '本体',
      }.contains(compact)) {
    return '';
  }
  return compact;
}

// Explicit disc, language and edit directories still protect partial queues.
// Cross-folder uniqueness alone cannot prove that DiscA's 01 belongs to DiscB.
Set<String> _variants(String path, {bool caption = false}) {
  final parts = _contentIdentity(path).split('/');
  final translationFolder =
      caption &&
      _subtitleParent(path)
          .split('/')
          .any(
            (part) => const {
              '字幕',
              '歌词',
              '歌詞',
              'subtitles',
              'subtitle',
              'subs',
              'lyrics',
              'lyric',
            }.contains(part),
          );
  return {
    for (final part in parts)
      if (RegExp(r'^(?:disc|disk|cd|分碟|碟)[ _\-]*\d+[ab]?$').hasMatch(part))
        normalizeForMatching(part),
    for (final part in parts)
      if (RegExp(r'^(?:disc|disk|cd)[ _\-]*[a-z]$').hasMatch(part))
        normalizeForMatching(part),
    for (final part in parts)
      if (!translationFolder &&
          const {
            '日本語',
            '日文',
            'japanese',
            'ja',
            'jp',
            '中文',
            '简体',
            '簡體',
            '繁体',
            '繁體',
            '简体中文',
            '繁體中文',
            'zh-cn',
            'zh-tw',
            'english',
            'en',
          }.contains(part))
        'language:$part',
  };
}

bool _variantCompatible(String audio, String caption) {
  final a = _variants(audio), b = _variants(caption, caption: true);
  return a.length == b.length && a.containsAll(b);
}

int _isTxt(String name) =>
    _baseName(name).toLowerCase().endsWith('.txt') ? 1 : 0;

int _subtitleDirectoryRank(String audio, String caption) {
  if (_subtitleParent(audio) == _subtitleParent(caption)) return 2;
  return _contentIdentity(audio) == _contentIdentity(caption) ? 1 : 0;
}

bool subtitleDirectoryMatches(String audio, String caption) =>
    _subtitleDirectoryRank(audio, caption) > 0;

/// 某文件名是否是可导入/可匹配的字幕或歌词文件（按扩展名）。
bool isSubtitleFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return matchSubtitleExtensions.contains(name.substring(dot).toLowerCase());
}

bool isSubtitleCandidateFileName(String name) {
  final base = _baseName(name).toLowerCase();
  return subtitleCandidateExtensions.any(base.endsWith);
}
