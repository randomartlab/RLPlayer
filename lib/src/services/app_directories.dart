import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Desktop files remain visible in Finder; internal databases retain the
/// existing application-support location and schema.
class AppDirectories {
  static String get home =>
      Platform.environment['HOME'] ?? Directory.current.path;

  static String get browseRoot =>
      Platform.isMacOS ? home : '/storage/emulated/0';

  static Future<String> downloadRoot() async {
    if (Platform.isMacOS) {
      final downloads = await getDownloadsDirectory();
      return p.join(downloads?.path ?? p.join(home, 'Downloads'), 'RLPlayer');
    }
    final storage =
        await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    return p.join(storage.path, 'RLPlayer-downloads');
  }

  static String get subtitleRoot =>
      p.join(home, 'Music', 'RLPlayer', 'Subtitles');

  static Future<Directory> dataDirectory() => Platform.isMacOS
      ? getApplicationSupportDirectory()
      : getApplicationDocumentsDirectory();
}
