import '../services/work_identity.dart';

class WorkEdition {
  const WorkEdition({
    required this.code,
    required this.label,
    this.serverId,
    this.original = false,
  });
  final String code, label;
  final int? serverId;
  final bool original;
}

String editionLanguageLabel(String lang) => switch (lang.toUpperCase()) {
  'CHI_HANS' || 'ZH_CN' || 'ZH-CN' || '簡体中文' || '简体中文' => '简体中文版',
  'CHI_HANT' || 'ZH_TW' || 'ZH-TW' || '繁體中文' || '繁体中文' => '繁体中文版',
  'JPN' || 'JA_JP' || '日本語' => '日文版',
  'ENG' || 'EN_US' => '英文版',
  'KO_KR' || 'KOR' || 'KO-KR' => '韩文版',
  _ => lang,
};
List<WorkEdition> workEditionsFromJson(Map<String, dynamic> json) {
  final current = canonicalWorkKey('${json['source_id'] ?? 'RJ${json['id']}'}');
  final translation = json['translation_info'] is Map
      ? json['translation_info'] as Map
      : const {};
  final original = canonicalWorkKey(
    '${json['original_workno'] ?? translation['original_workno']}',
  );
  final out = <String, WorkEdition>{};
  void add(dynamic value, {bool inDb = false}) {
    if (value is! Map) return;
    final code = canonicalWorkKey('${value['source_id'] ?? value['workno']}');
    if (code == null || code == current) return;
    final isOriginal = value['is_original'] == true || code == original;
    final language = '${value['lang'] ?? value['label'] ?? '其他版本'}';
    out[code] = WorkEdition(
      code: code,
      label: isOriginal ? '原版' : editionLanguageLabel(language),
      original: isOriginal,
      serverId: inDb ? int.tryParse('${value['id']}') : null,
    );
  }

  for (final row in json['language_editions'] as List? ?? []) {
    add(row);
  }
  for (final row in json['other_language_editions_in_db'] as List? ?? []) {
    add(row, inDb: true);
  }
  if (original != null && original != current)
    out.putIfAbsent(
      original,
      () => WorkEdition(code: original, label: '原版', original: true),
    );
  final parent = canonicalWorkKey('${translation['parent_workno']}');
  if (parent != null && parent != current)
    out.putIfAbsent(
      parent,
      () => WorkEdition(
        code: parent,
        label: editionLanguageLabel('${translation['lang'] ?? '对应语言版'}'),
      ),
    );
  return out.values.toList()..sort(
    (a, b) => a.original == b.original
        ? a.label.compareTo(b.label)
        : a.original
        ? -1
        : 1,
  );
}

String? onlineCaptionLabel({
  required bool hasSubtitle,
  String? language,
  String title = '',
}) {
  if (!hasSubtitle) return null;
  final lang = language?.toUpperCase() ?? '';
  if (lang == 'CHI_HANS' || title.contains('简体') || title.contains('簡体'))
    return '站点·简中字幕';
  if (lang == 'CHI_HANT' || title.contains('繁体') || title.contains('繁體'))
    return '站点·繁中字幕';
  return '站点字幕/歌词';
}
