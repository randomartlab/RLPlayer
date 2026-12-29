import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../models/subtitle_entry.dart';
import 'subtitle_matcher.dart';
import 'subtitle_store.dart';
import 'work_identity.dart';

/// Rebuild in bounded pages. IO failure, cancellation, or a changed revision
/// leaves the active generation untouched, including a temporarily unmounted root.
Future<void> rebuildSubtitleIndex(
  SubtitleStore store,
  String root, {
  bool allowEmpty = false,
  void Function(int count)? onProgress,
  bool Function()? cancelled,
}) => store.serialized(() async {
  final dir = Directory(root);
  if (!await dir.exists()) throw StateError('字幕目录不存在，已保留旧索引');
  final candidate = await store.beginGeneration(root);
  final receive = ReceivePort();
  final done = Completer<void>();
  SendPort? acknowledgement;
  var count = 0;
  var finishing = false;
  final listener = receive.listen((dynamic message) async {
    try {
      if (message is List) throw StateError('扫描工作进程失败：${message.first}');
      if (message == null) {
        if (!done.isCompleted && !finishing) throw StateError('扫描工作进程中断，旧索引保留');
        return;
      }
      final map = message as Map;
      if (map['port'] != null) {
        acknowledgement = map['port'] as SendPort;
        return;
      }
      if (map['rows'] != null) {
        if (cancelled?.call() ?? false) throw StateError('重建已取消，旧索引保留');
        final rows = (map['rows'] as List)
            .map(
              (r) => SubtitleEntry.fromRow(Map<String, Object?>.from(r as Map)),
            )
            .toList();
        await store.stage(candidate.generation, rows);
        count += rows.length;
        onProgress?.call(count);
        acknowledgement!.send(true);
      } else if (map['done'] == true) {
        finishing = true;
        if (cancelled?.call() ?? false) throw StateError('重建已取消，旧索引保留');
        await store.publish(
          candidate.generation,
          candidate.revision,
          root,
          allowEmpty: allowEmpty,
        );
        await store.pruneOldGenerations();
        if (!done.isCompleted) done.complete();
      }
    } catch (e, st) {
      acknowledgement?.send(false);
      if (!done.isCompleted) done.completeError(e, st);
    }
  });
  final worker = await Isolate.spawn(
    _scan,
    {'root': root, 'port': receive.sendPort},
    onError: receive.sendPort,
    onExit: receive.sendPort,
  );
  try {
    await done.future;
  } finally {
    worker.kill(priority: Isolate.immediate);
    await listener.cancel();
    receive.close();
  }
});

Future<void> _scan(Map data) async {
  final output = data['port'] as SendPort;
  final root = data['root'] as String;
  final inbox = ReceivePort();
  final iterator = StreamIterator(inbox);
  output.send({'port': inbox.sendPort});
  final rows = <Map<String, Object?>>[];
  Future<void> flush() async {
    if (rows.isEmpty) return;
    output.send({'rows': List.of(rows)});
    if (!await iterator.moveNext() || iterator.current != true) {
      throw StateError('扫描已中断');
    }
    rows.clear();
  }

  Future<void> walk(Directory dir) async {
    await for (final entity in dir.list(followLinks: false)) {
      if (p.basename(entity.path).startsWith('.')) continue;
      if (entity is Directory) {
        await walk(entity);
      } else if (entity is File && isSubtitleFileName(entity.path)) {
        final stat = entity.statSync();
        final rel = p.relative(entity.path, from: root).replaceAll(r'\', '/');
        final parts = rel.split('/');
        final flat = RegExp(
          r'^([a-f0-9]{64})_(.+)$',
        ).firstMatch(p.basename(entity.path));
        final managed =
            parts.length >= 3 &&
            parts[1] == '版本' &&
            (flat != null ||
                (parts.length == 4 &&
                    RegExp(r'^[a-f0-9]{64}$').hasMatch(parts[2])));
        final name = managed && flat != null
            ? flat[2]!
            : p.basename(entity.path);
        rows.add({
          'path': entity.path,
          'name': name,
          'directory': managed
              ? parts[0]
              : (p.dirname(rel) == '.' ? '' : p.dirname(rel)),
          'relative_path': managed ? '${parts[0]}/$name' : rel,
          'content_hash': managed ? (flat?[1] ?? parts[2]) : null,
          'size_bytes': stat.size,
          'modified_at': stat.modified.millisecondsSinceEpoch,
          'source': 'library',
          'work_key': workKeyInPath(rel),
          'match_key': subtitleMatchKey(name),
          'original_name': name,
          'library_root': root,
        });
        if (rows.length >= 64) await flush();
      }
    }
  }

  try {
    await walk(Directory(root));
    // Only edited assets need a side metadata file. Normal immutable imports
    // reconstruct names/ownership from their deterministic physical path.
    final metadata = Directory(p.join(root, '.rlplayer', 'metadata'));
    if (await metadata.exists()) {
      await for (final entity in metadata.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        if (entity.lengthSync() > 32768) throw StateError('字幕元数据超过限制');
        final row = Map<String, Object?>.from(
          jsonDecode(entity.readAsStringSync()) as Map,
        );
        final path = row['path'] as String;
        if (!p.isWithin(root, path)) throw StateError('字幕元数据路径越界');
        if (File(path).existsSync()) {
          rows.add(row);
          if (rows.length >= 64) await flush();
        }
      }
    }
    await flush();
    output.send({'done': true});
  } finally {
    await iterator.cancel();
    inbox.close();
  }
}
