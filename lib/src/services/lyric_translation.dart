/// 整篇字幕翻译（T-B02）：取待译行、批量翻译、进度回报。
///
/// 与 `translation_service.dart` 分开的理由：那边只有"一段文本→一段译文"，
/// 而字幕是**一行一句、大量重复、且不能整体当一坨送过去**（送整篇会丢
/// 行对齐，回来切不回原句）。这一层负责把 Lyrics 拆成行、去重、再映射回
/// 每行，纯逻辑可单测。
library;

import '../models/lyric.dart';
import 'translation_service.dart';

/// 首尾占位符与空行不进翻译队列。
const String lyricPlaceholder = '♪';

bool isTranslatableLine(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  if (t == lyricPlaceholder) return false;
  // 纯符号/纯数字行（如 "—"、"1."）送过去只会浪费请求并原样回来。
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(t)) return false;
  // 本来就是中文的行不译（isMostlyChinese 同款判定，避免把汉字送出去绕一圈）。
  if (TranslationService.isMostlyChinese(t)) return false;
  return true;
}

/// 待译文本集合（去重）：重复句只请求一次，省一整轮的配额。
List<String> translatableTexts(Lyrics lyrics) {
  final seen = <String>{};
  final out = <String>[];
  for (final line in lyrics.lines) {
    if (!isTranslatableLine(line.text)) continue;
    if (seen.add(line.text.trim())) out.add(line.text.trim());
  }
  return out;
}

class LyricTranslationResult {
  const LyricTranslationResult({
    required this.map,
    required this.attempted,
    this.error,
  });

  /// 原文（trim 后）→ 译文。
  final Map<String, String> map;
  final int attempted;

  /// 整批失败时的原因（逐行失败不算，那些行按原文回落）。
  final String? error;

  bool get isEmpty => map.isEmpty;
  int get translatedCount => map.length;
}

/// 翻译整篇字幕。[batch] 可注入（默认真走网络），便于单测不碰网。
Future<LyricTranslationResult> translateLyrics(
  Lyrics lyrics, {
  required Future<Map<String, String>> Function(
    List<String> texts,
    void Function(int done, int total)? onProgress,
  )
  batch,
  void Function(int done, int total)? onProgress,
}) async {
  final texts = translatableTexts(lyrics);
  if (texts.isEmpty) {
    return const LyricTranslationResult(map: {}, attempted: 0);
  }
  try {
    final map = await batch(texts, onProgress);
    return LyricTranslationResult(map: map, attempted: texts.length);
  } catch (e) {
    // 整批失败要如实带出来：静默返回空 map 的话，UI 会显示"已翻译 0 行"，
    // 看起来像字幕本来就没内容，而不是网络/端点出问题。
    return LyricTranslationResult(
      map: const {},
      attempted: texts.length,
      error: '$e',
    );
  }
}

/// 走真实翻译服务。
///
/// 端点整体不可用时**必须抛错**而不是返回空 map：空 map 到了 UI 侧会显示成
/// 「已翻译 0 句」，看起来像字幕本来就没内容，把故障伪装成成功（v1.7.3
/// 所有翻译点了都没反应，正是因为这个静默回落）。
Future<Map<String, String>> defaultBatch(
  List<String> texts,
  void Function(int done, int total)? onProgress,
) async {
  // 字幕不能截：一首歌常见 100+ 行，只译前 80 行会后半首没译文。
  // 文件树才用 defaultMaxItems 控住单次耗时。
  final batch = await TranslationService.translateBatchDetailed(
    texts,
    maxItems: 300,
    onProgress: onProgress,
  );
  if (batch.unavailable) {
    throw TranslationUnavailableException(batch.userMessage);
  }
  return batch.map;
}

/// 一行该显示的译文（无则 null）。
///
/// 用 trim 后的键查，因为 [translatableTexts] 收集时做了 trim；
/// 不做两边一致的话，行首带空格的字幕永远查不到译文（表现为"切了译文
/// 只有部分行变了"）。
String? translationFor(Map<String, String> map, String text) {
  final direct = map[text];
  if (direct != null) return direct;
  return map[text.trim()];
}
