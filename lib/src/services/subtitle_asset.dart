import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Original names are logical metadata, not a filesystem requirement. Android
/// shared storage has byte limits and rejects FAT-style reserved characters.
bool requiresShortSubtitleName(String name) =>
    utf8.encode(name).length > 175 ||
    name.contains(RegExp(r'[<>:"|?*]')) ||
    name.endsWith('.') ||
    name.endsWith(' ');

String subtitleAssetRelativePath(
  String? work,
  String name,
  String contentHash, {
  String? logicalPath,
}) {
  // Identical text/name in two discs is still two logical associations.
  final physical = logicalPath != null
      ? '${contentHash}_${sha256.convert(utf8.encode('$logicalPath/$name')).toString().substring(0, 16)}${p.extension(name)}'
      : requiresShortSubtitleName(name)
      ? '${contentHash}_${sha256.convert(utf8.encode(name)).toString().substring(0, 16)}${p.extension(name)}'
      : '${contentHash}_$name';
  return p.join(work ?? '待关联', '版本', physical);
}

File subtitleMetadataFile(String root, String path) => File(
  p.join(
    root,
    '.rlplayer',
    'metadata',
    '${sha256.convert(utf8.encode(path))}.json',
  ),
);

void writeSubtitleMetadata(String root, Map row, {bool flush = true}) {
  final file = subtitleMetadataFile(root, row['path'] as String);
  file.parent.createSync(recursive: true);
  final part = File('${file.path}.part');
  part.writeAsStringSync(jsonEncode(row), flush: flush);
  part.renameSync(file.path);
}
