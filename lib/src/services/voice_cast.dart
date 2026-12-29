import 'package:html/parser.dart' as html;

List<String> voiceCastFromJson(Map data) {
  final names = <String>{};
  void add(dynamic value) {
    if (value is String && value.trim().isNotEmpty) names.add(value.trim());
    if (value is List) {
      for (final item in value) add(item);
    }
    if (value is Map) add(value['name'] ?? value['creator_name']);
  }

  add(data['vas']);
  add(data['voice_actors']);
  final authors = data['authors'];
  if (authors is Map) {
    for (final entry in authors.entries) {
      if (_voiceRole('${entry.key}')) add(entry.value);
    }
  }
  if (authors is List) {
    for (final author in authors.whereType<Map>()) {
      if (_voiceRole('${author['role']}'))
        add(author['creators'] ?? author['name']);
    }
  }
  final creators = data['creators'];
  if (creators is List) {
    for (final group in creators.whereType<Map>()) {
      if (_voiceRole('${group['role']}'))
        add(group['creators'] ?? group['name']);
    }
  }
  return names.toList();
}

bool _voiceRole(String role) => RegExp(
  r'voice_by|voice.?actor|^cv$|声優|聲優|声优',
  caseSensitive: false,
).hasMatch(role);

/// Parse only the role-labelled product information block, never arbitrary
/// creator links in recommendations (illustrators/scenario writers aren't CVs).
List<String> voiceCastFromHtml(String text) {
  final document = html.parse(text);
  final names = <String>{};
  for (final label in document.querySelectorAll('th,dt')) {
    if (!_voiceRole(label.text.trim())) continue;
    final row = label.parent;
    final value = row?.querySelector(label.localName == 'dt' ? 'dd' : 'td');
    if (value == null) continue;
    final links = value.querySelectorAll('a');
    if (links.isNotEmpty) {
      names.addAll(links.map((a) => a.text.trim()).where((s) => s.isNotEmpty));
    } else {
      names.addAll(
        value.text
            .split(RegExp(r'[/／、\n]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty),
      );
    }
  }
  return names.toList();
}
