import 'dart:io';
import 'package:flutter/services.dart';

/// Android checks available bytes before extraction and periodically between
/// bounded batches. A failed probe is explicit rather than silently assuming space.
Future<void> ensureSubtitleDiskBudget(String path) async {
  if (!Platform.isAndroid && !Platform.isMacOS) return;
  if (Platform.isMacOS) {
    // This service also runs in plain Dart import/recovery workers. Do not
    // require a Flutter messenger there. df reports available 1 KiB blocks.
    var directory = Directory(path);
    while (!await directory.exists() &&
        directory.parent.path != directory.path) {
      directory = directory.parent;
    }
    final probe = await Process.run('/bin/df', ['-kP', directory.path]);
    final lines = probe.stdout.toString().trim().split('\n');
    final columns = lines.last.trim().split(RegExp(r'\s+'));
    final blocks = columns.length >= 4 ? int.tryParse(columns[3]) : null;
    if (probe.exitCode != 0 || blocks == null) {
      throw StateError('无法确认字幕库可用空间，已安全暂停');
    }
    if (blocks * 1024 < 512 * 1024 * 1024) {
      throw StateError('字幕库可用空间不足 512MiB，已安全暂停；已有字幕和索引保留');
    }
    return;
  }
  final bytes = await const MethodChannel(
    'dev.rlplayer/storage',
  ).invokeMethod<int>('availableBytes', {'path': path});
  if (bytes == null || bytes < 512 * 1024 * 1024)
    throw StateError('字幕库可用空间不足 512MiB，已安全暂停；已有字幕和索引保留');
}
