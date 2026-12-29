import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/subtitle_entry.dart';
import 'scan_rules.dart' show decodeTextWithFallback;
import 'subtitle_archive.dart' show sanitizeArchivePath;
import 'subtitle_formats.dart';
import 'subtitle_matcher.dart';
import 'subtitle_store.dart';
import 'subtitle_zip_reader.dart';
import 'work_identity.dart';
import 'storage_budget.dart';
import 'subtitle_asset.dart';
import 'app_log.dart';

class SubtitleImportProgress {
  const SubtitleImportProgress({
    this.imported = 0,
    this.duplicates = 0,
    this.rejected = 0,
    this.errors = 0,
    this.nested = 0,
    this.current = '',
    this.state = 'running',
    this.message,
    this.decompressed = 0,
  });
  final int imported, duplicates, rejected, errors, nested;
  final int decompressed;
  final String current, state;
  final String? message;
  bool get running => state == 'running';
  String get summary =>
      '已导入 $imported 条，已存在 $duplicates 条，跳过 $rejected 条，失败 $errors 条';
  Map<String, Object?> toMap() => {
    'imported': imported,
    'duplicates': duplicates,
    'rejected': rejected,
    'errors': errors,
    'nested': nested,
    'current': current,
    'state': state,
    'message': message,
    'decompressed': decompressed,
  };
  factory SubtitleImportProgress.fromMap(Map map) => SubtitleImportProgress(
    imported: map['imported'] as int? ?? 0,
    duplicates: map['duplicates'] as int? ?? 0,
    rejected: map['rejected'] as int? ?? 0,
    errors: map['errors'] as int? ?? 0,
    nested: map['nested'] as int? ?? 0,
    current: map['current'] as String? ?? '',
    state: map['state'] as String? ?? 'running',
    message: map['message'] as String?,
    decompressed: map['decompressed'] as int? ?? 0,
  );
}

/// One worker and one unacknowledged, bounded batch. Files are invisible until
/// prepared is durable, rename is complete, and DB records have been committed.
class SubtitleImporter {
  SubtitleImporter(this.store);
  final SubtitleStore store;
  String? _cancelPath;
  void cancel() {
    final path = _cancelPath;
    if (path != null) File(path).writeAsStringSync('pause', flush: true);
  }

  /// Restore directory associations lost by pre-v3 imports when the unchanged
  /// original ZIP is still on device. Reading the durable source receipt means
  /// the user never has to locate/reselect tens of thousands of captions.
  /// Missing or replaced inputs leave existing assets and jobs untouched.
  Future<int> recoverLegacyImports(
    String root, {
    void Function(SubtitleImportProgress)? onProgress,
    bool Function()? cancelled,
  }) async {
    await store.ensure();
    var after = '', recovered = 0;
    while (cancelled?.call() != true) {
      final jobs = await store.db.query(
        'subtitle_jobs',
        where:
            'root=? AND kind=? AND id>? AND '
            '((state=? AND import_version<3) OR alignment_recovery=1)',
        whereArgs: [root, 'import', after, 'completed'],
        orderBy: 'id',
        limit: 8,
      );
      if (jobs.isEmpty) break;
      for (final job in jobs) {
        after = job['id'] as String;
        if (cancelled?.call() == true) return recovered;
        try {
          final saved = job['source_identity'] as String?;
          if (saved == null) continue;
          final sources = (jsonDecode(job['sources'] as String) as List)
              .cast<String>();
          if (sources.isEmpty ||
              sources.any(
                (path) =>
                    !path.toLowerCase().endsWith('.zip') ||
                    !File(path).existsSync(),
              ))
            continue;
          final identities = jsonDecode(saved) as List;
          final legacy = identities.every(
            (e) => e is Map && !e.containsKey('version'),
          );
          if (jsonEncode(
                await _identitiesInBackground(sources, legacy: legacy),
              ) !=
              saved)
            continue;
          await store.updateJob(after, {'alignment_recovery': 1});
          final result = await run(
            sources,
            root,
            resumeId: after,
            onProgress: onProgress,
          );
          if (result.state == 'completed') {
            await store.updateJob(after, {'alignment_recovery': 0});
            recovered++;
          }
        } catch (e) {
          AppLog.instance.warn(
            'Subtitle',
            '旧导入目录自动恢复暂缓 job=$after error=${e.runtimeType}',
          );
        }
      }
    }
    return recovered;
  }

  Future<SubtitleImportProgress> run(
    List<String> paths,
    String root, {
    String? resumeId,
    void Function(SubtitleImportProgress)? onProgress,
  }) => store.serialized(() async {
    await store.ensure();
    paths = paths.toSet().toList();
    if (paths.isEmpty) throw ArgumentError('请选择导入文件');
    onProgress?.call(const SubtitleImportProgress(current: '正在快速校验压缩包与检查点…'));
    final identities = await _identitiesInBackground(paths);
    final identity = jsonEncode(identities);
    final receiptSource = sha256
        .convert(utf8.encode('$root|$identity|logical-paths-v3'))
        .toString();
    final filesOnly = paths.every((path) => FileSystemEntity.isFileSync(path));
    var auto = resumeId == null && filesOnly
        ? await store.matchingImport(root, identity)
        : null;
    if (auto == null && resumeId == null && filesOnly) {
      final old = await store.importForSources(root, jsonEncode(paths));
      if (old != null && old['source_identity'] != null) {
        final previous = jsonDecode(old['source_identity'] as String) as List;
        if (previous.every((e) => e is Map && !e.containsKey('version')) &&
            jsonEncode(await _identitiesInBackground(paths, legacy: true)) ==
                old['source_identity']) {
          await store.updateJob(old['id'] as String, {
            'source_identity': identity,
          });
          auto = old;
        }
      }
    }
    final requestedResume = resumeId;
    final previousJob = requestedResume == null
        ? auto
        : await store.job(requestedResume);
    var retryFromStart = false;
    if (previousJob != null &&
        (previousJob['import_version'] as int? ?? 0) < 2) {
      await store.seedArchiveReceipts(
        previousJob['id'] as String,
        receiptSource,
        rootOnly: true,
      );
      // Retry older failures even if a later success advanced their cursor.
      // Committed receipts avoid extracting successful captions again.
      await store.updateJob(previousJob['id'] as String, {
        'import_version': 2,
        if (previousJob['state'] != 'completed') ...{
          'checkpoint': null,
          'errors': 0,
          'rejected': 0,
        },
      });
      auto = previousJob;
      if (previousJob['state'] != 'completed') {
        resumeId = previousJob['id'] as String;
        retryFromStart = true;
      }
    }
    if (previousJob != null &&
        (previousJob['import_version'] as int? ?? 0) < 3) {
      // Replay old directory entries: prior receipts may have collapsed two
      // logical associations into one physical file. Root captions remain fast.
      await store.seedArchiveReceipts(
        previousJob['id'] as String,
        receiptSource,
        rootOnly: true,
      );
      await store.updateJob(previousJob['id'] as String, {
        'import_version': 3,
        'checkpoint': null,
      });
      auto = null;
      resumeId = previousJob['id'] as String;
      retryFromStart = true;
    }
    if (auto != null && auto['state'] == 'completed') {
      var offset = 0, afterRow = 0, valid = true;
      while (valid) {
        final assets = await store.committedAssets(
          auto['id'] as String,
          afterRow: afterRow,
        );
        if (assets.isEmpty) break;
        valid = await _verifyAssets(assets);
        offset += assets.length;
        afterRow = assets.last['rowid'] as int;
        onProgress?.call(
          SubtitleImportProgress(
            duplicates: offset,
            current: '快速核对已完成文件，无需重新解压…',
          ),
        );
      }
      if (valid && offset > 0) {
        final done = SubtitleImportProgress(
          duplicates: offset,
          state: 'completed',
          message: '原压缩包已完成，已快速核对并跳过',
        );
        onProgress?.call(done);
        return done;
      }
    } else if (auto != null) {
      resumeId = auto['id'] as String;
    }
    final id = resumeId ?? DateTime.now().microsecondsSinceEpoch.toString();
    final staging = Directory(p.join(root, '.rlplayer', 'jobs', id));
    await staging.create(recursive: true);
    await ensureSubtitleDiskBudget(root);
    final cancelFile = File(p.join(staging.path, 'cancel'));
    if (await cancelFile.exists()) await cancelFile.delete();
    _cancelPath = cancelFile.path;
    if (resumeId == null) {
      await store.putJob({
        'id': id,
        'kind': 'import',
        'root': root,
        'sources': jsonEncode(paths),
        'state': 'running',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'import_version': 3,
      });
    } else {
      final previous = await store.job(id);
      if (previous == null || previous['root'] != root)
        throw StateError('恢复任务目录不一致，原有字幕保留');
      await store.updateJob(id, {
        'state': 'running',
        'detail': null,
        if (previous['state'] == 'partial') 'errors': 0,
        if (previous['state'] == 'partial') 'rejected': 0,
      });
    }
    final port = ReceivePort();
    final completer = Completer<SubtitleImportProgress>();
    SendPort? acknowledgements;
    var finishing = false;
    var committedBatches = 0;
    Future<void> handling = Future.value();
    Future<void> handle(dynamic message) async {
      if (completer.isCompleted) return;
      try {
        if (message is List) throw StateError('导入工作进程失败：${message.first}');
        if (message == null) {
          if (!finishing) throw StateError('导入工作进程中断；已提交内容保留，可继续');
          return;
        }
        final map = message as Map;
        if (map['type'] == 'ready') {
          acknowledgements = map['port'] as SendPort;
        } else if (map['type'] == 'metrics') {
          AppLog.instance.info('Import', 'job=$id metrics=${jsonEncode(map)}');
        } else if (map['type'] == 'lookup') {
          acknowledgements!.send(
            await store.archiveReceipts(
              receiptSource,
              (map['positions'] as List).cast<String>(),
            ),
          );
        } else if (map['type'] == 'failure') {
          AppLog.instance.capture(
            'Import',
            StateError(map['error'] as String),
            StackTrace.fromString(map['stack'] as String? ?? ''),
            details: 'job=$id file=${map['name']} stage=${map['stage']}',
          );
        } else if (map['type'] == 'skipped') {
          await store.recordSkipped(
            id,
            map['count'] as int,
            map['cursor'] == null
                ? null
                : Map<String, Object?>.from(map['cursor'] as Map),
          );
          final job = (await store.job(id))!;
          acknowledgements!.send({
            'imported': job['imported'],
            'duplicates': job['duplicates'],
          });
        } else if (map['type'] == 'batch') {
          if (committedBatches++ % 16 == 0)
            await ensureSubtitleDiskBudget(root);
          final items = (map['items'] as List).cast<Map>();
          for (final item in items) {
            _validateTargetPath(root, (item['row'] as Map)['path'] as String);
          }
          await store.prepareBatch(id, items);
          acknowledgements!.send(true);
        } else if (map['type'] == 'committed') {
          final items = (map['items'] as List).cast<Map>();
          final entries = items
              .map(
                (item) => SubtitleEntry.fromRow(
                  Map<String, Object?>.from(item['row'] as Map),
                ),
              )
              .toList();
          await store.commitBatch(
            id,
            items,
            entries,
            checkpoint:
                map['checkpoint_blocked'] == true ||
                    items.last['cursor'] == null
                ? null
                : Map<String, Object?>.from(items.last['cursor'] as Map),
          );
          final job = (await store.job(id))!;
          if (committedBatches == 1)
            onProgress?.call(
              SubtitleImportProgress(
                imported: job['imported'] as int,
                duplicates: job['duplicates'] as int,
                current: '已提交首批字幕，继续导入…',
              ),
            );
          acknowledgements!.send({
            'imported': job['imported'],
            'duplicates': job['duplicates'],
          });
        } else if (map['type'] == 'progress' || map['type'] == 'done') {
          final last = SubtitleImportProgress.fromMap(map);
          // Success counters are written with mappings, never ahead of a commit.
          await store.updateJob(id, {
            if (last.state == 'partial') 'checkpoint': null,
            'state': last.state,
            'rejected': last.rejected,
            'errors': last.errors,
            'detail': last.message,
          });
          onProgress?.call(last);
          if (map['type'] == 'done') completer.complete(last);
        }
      } catch (e, st) {
        AppLog.instance.capture(
          'Import',
          e,
          st,
          details:
              'job=$id stage=${message is Map ? message['type'] : 'worker'}',
        );
        acknowledgements?.send(false);
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    }

    final subscription = port.listen((dynamic message) {
      if (message is Map && message['type'] == 'done') finishing = true;
      handling = handling.then((_) => handle(message));
    });
    Isolate? worker;
    try {
      await _recoverPrepared(id, root, receiptSource);
      if (retryFromStart) await store.updateJob(id, {'checkpoint': null});
      if (await cancelFile.exists()) throw const _Paused('任务在校验输入时暂停，已有内容保留');
      final job = (await store.job(id))!;
      final savedIdentity = job['source_identity'] as String?;
      if (savedIdentity != null && savedIdentity != identity) {
        final saved = jsonDecode(savedIdentity) as List;
        final legacy = saved.every(
          (e) =>
              e is Map && e.containsKey('sha256') && !e.containsKey('version'),
        );
        if (!legacy ||
            jsonEncode(await _identitiesInBackground(paths, legacy: true)) !=
                savedIdentity) {
          throw StateError('输入内容已变化，请重新发起导入；已有字幕保留');
        }
      }
      await store.updateJob(id, {'source_identity': identity});
      worker = await Isolate.spawn(
        _worker,
        {
          'port': port.sendPort,
          'paths': paths,
          'root': root,
          'staging': staging.path,
          'cancel': cancelFile.path,
          'checkpoint': job['checkpoint'] == null
              ? null
              : jsonDecode(job['checkpoint'] as String),
          'imported': job['imported'],
          'duplicates': job['duplicates'],
          'rejected': job['rejected'],
          'errors': job['errors'],
          'receipt_source': receiptSource,
          'has_receipts': await store.hasArchiveReceipts(receiptSource),
        },
        onError: port.sendPort,
        onExit: port.sendPort,
      );
      return await completer.future;
    } catch (e) {
      await store.updateJob(id, {'state': 'interrupted', 'detail': '$e'});
      rethrow;
    } finally {
      _cancelPath = null;
      worker?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      await handling;
      port.close();
    }
  });

  Future<void> _recoverPrepared(
    String job,
    String root,
    String receiptSource,
  ) async {
    while (true) {
      final items = await store.prepared(job);
      if (items.isEmpty) break;
      final recovered = <Map>[];
      for (final record in items) {
        final item = jsonDecode(record['payload'] as String) as Map;
        item['receipt_source'] = receiptSource;
        item['recovered'] = true;
        await _commitFile(root, item);
        recovered.add(item);
      }
      final last = recovered.last;
      await store.commitBatch(
        job,
        recovered,
        recovered
            .map(
              (item) => SubtitleEntry.fromRow(
                Map<String, Object?>.from(item['row'] as Map),
              ),
            )
            .toList(),
        checkpoint: last['cursor'] == null
            ? null
            : Map<String, Object?>.from(last['cursor'] as Map),
      );
    }
  }

  Future<void> _commitFile(String root, Map item) async {
    final row = item['row'] as Map;
    var target = row['path'] as String;
    final name = row['original_name'] as String? ?? row['name'] as String;
    if (requiresShortSubtitleName(name)) {
      target = p.join(
        root,
        subtitleAssetRelativePath(
          row['work_key'] as String?,
          name,
          row['content_hash'] as String,
          logicalPath:
              row['relative_path'] != '${row['work_key'] ?? '待关联'}/$name'
              ? row['relative_path'] as String?
              : null,
        ),
      );
      row['path'] = target;
      item['metadata'] = true;
    }
    _checkTarget(root, target);
    final hash = row['content_hash'] as String;
    final dest = File(target), part = File(item['part'] as String);
    final packed = item['packed_offset'] is int;
    if (await dest.exists()) {
      if (await _hashFile(dest) != hash) {
        // A prepared packed write may have stopped mid-copy. Only our
        // unpublished, content-addressed destination can be repaired here.
        if (packed && item['existing'] != true) {
          await _writePackedAsset(root, item, target, hash);
          if (item['metadata'] == true) writeSubtitleMetadata(root, row);
          return;
        }
        throw StateError('已存在文件校验不符，保留原文件并停止：$target');
      }
      if (!packed && await part.exists()) await part.delete();
    } else {
      if (packed) {
        await _writePackedAsset(root, item, target, hash);
        if (item['metadata'] == true) writeSubtitleMetadata(root, row);
        return;
      }
      if (!await part.exists() || await _hashFile(part) != hash) {
        throw StateError('待恢复字幕暂不可用，已保留旧索引：$target');
      }
      await dest.parent.create(recursive: true);
      _checkTarget(root, target);
      await part.rename(target);
    }
    if (item['metadata'] == true) writeSubtitleMetadata(root, row);
  }
}

Future<void> _writePackedAsset(
  String root,
  Map item,
  String target,
  String hash,
) async {
  final path = item['part'] as String;
  _validateTargetPath(p.join(root, '.rlplayer', 'jobs'), path);
  final source = await File(path).open();
  late List<int> bytes;
  try {
    await source.setPosition(item['packed_offset'] as int);
    bytes = await source.read(item['packed_size'] as int);
  } finally {
    await source.close();
  }
  if (bytes.length != item['packed_size'] ||
      sha256.convert(bytes).toString() != hash) {
    throw StateError('恢复批次内容校验失败，保留原索引');
  }
  await Directory(p.dirname(target)).create(recursive: true);
  _checkTarget(root, target);
  await File(target).writeAsBytes(bytes, flush: true);
}

Future<String> _hashFile(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

void _validateTargetPath(String root, String path) {
  if (!p.isWithin(p.absolute(root), p.absolute(path))) {
    throw StateError('字幕写入路径越界');
  }
}

void _checkTarget(String root, String path) {
  _validateTargetPath(root, path);
  var current = Directory(p.dirname(path));
  while (p.isWithin(root, current.path) || p.equals(root, current.path)) {
    if (FileSystemEntity.typeSync(current.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw StateError('字幕库内链接目录不可写');
    }
    if (p.equals(root, current.path)) break;
    current = current.parent;
  }
}

Future<void> _worker(Map<String, Object?> options) async {
  final output = options['port'] as SendPort;
  final inbox = ReceivePort();
  final iterator = StreamIterator(inbox);
  output.send({'type': 'ready', 'port': inbox.sendPort});
  final worker = _ImportWorker(options, output, () async {
    if (!await iterator.moveNext() || iterator.current == false) {
      throw const _CommitFailure();
    }
    return iterator.current is Map ? iterator.current as Map : null;
  });
  try {
    await worker.run();
  } catch (e) {
    if (e is _CommitFailure) {
      output.send({
        'type': 'done',
        ...worker.snapshot('interrupted'),
        'message': '写入中断，可从已提交位置继续',
      });
    } else {
      try {
        await worker.finish(e is _Paused ? 'paused' : 'partial', '$e');
      } catch (failure) {
        output.send({
          'type': 'done',
          ...worker.snapshot('interrupted'),
          'message': '$failure',
        });
      }
    }
  } finally {
    await iterator.cancel();
    inbox.close();
  }
}

class _CommitFailure implements Exception {
  const _CommitFailure();
}

class _Paused implements Exception {
  const _Paused(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

class _ImportWorker {
  _ImportWorker(this.options, this.output, this.waitAck) {
    imported = options['imported'] as int? ?? 0;
    duplicates = options['duplicates'] as int? ?? 0;
    rejected = options['rejected'] as int? ?? 0;
    errors = options['errors'] as int? ?? 0;
  }
  final Map<String, Object?> options;
  final SendPort output;
  final Future<Map?> Function() waitAck;
  int sourceIndex = 0;
  bool _canCheckpoint = true;
  Map? get checkpoint => _canCheckpoint ? options['checkpoint'] as Map? : null;
  String get root => options['root'] as String;
  String get staging => options['staging'] as String;
  int imported = 0,
      duplicates = 0,
      rejected = 0,
      errors = 0,
      nested = 0,
      seen = 0,
      expanded = 0,
      written = 0;
  String current = '', lastError = '';
  final batch = <Map<String, Object?>>[];
  int batchBytes = 0;
  final Map<String, List<int>> pendingWrites = {};
  final Map<String, int> timing = {};
  final clock = Stopwatch()..start();
  int lastReport = 0;
  int decompressed = 0;
  int lastCheck = -100;
  int nestedMemory = 0;
  final Set<String> checkedDirectories = {};
  final Set<String> createdDirectories = {};
  final Map<String, Set<String>> existingAssets = {};
  Set<String> assetsIn(String directory) {
    final cached = existingAssets[directory];
    if (cached != null) return cached;
    if (existingAssets.length >= 32)
      existingAssets.remove(existingAssets.keys.first);
    final dir = Directory(directory);
    return existingAssets[directory] = dir.existsSync()
        ? dir
              .listSync(followLinks: false)
              .map((e) => p.basename(e.path))
              .toSet()
        : <String>{};
  }

  Map<String, Object?> _receipts = {};
  String? _receiptWindow;
  int _skipped = 0;
  Map<String, Object?>? _skippedCursor;
  final Map<String, int> failureKinds = {};
  bool _checkpointBlocked = false;
  void failure(String name, Object error, StackTrace stack) {
    _checkpointBlocked = true;
    errors++;
    lastError = '$name：$error';
    final key = error is FileSystemException
        ? 'filesystem:${error.osError?.errorCode}'
        : error.runtimeType.toString();
    final n = failureKinds.update(key, (v) => v + 1, ifAbsent: () => 1);
    if (n <= 4 || n % 1000 == 0)
      output.send({
        'type': 'failure',
        'name': name,
        'error': error.toString(),
        'stack': stack.toString(),
        'stage': 'extract-or-write',
        'count': n,
      });
  }

  Future<void> flushSkipped() async {
    if (_skipped == 0) return;
    output.send({
      'type': 'skipped',
      'count': _skipped,
      'cursor': _checkpointBlocked ? null : _skippedCursor,
    });
    final counts = await waitAck();
    if (counts != null) {
      imported = counts['imported'] as int;
      duplicates = counts['duplicates'] as int;
    }
    _skipped = 0;
  }

  void check() {
    if (clock.elapsedMilliseconds - lastCheck < 80) return;
    lastCheck = clock.elapsedMilliseconds;
    if (File(options['cancel'] as String).existsSync()) {
      throw const _Paused('任务已暂停，已导入内容保留');
    }
  }

  void account(int n) {
    expanded += n;
    if (expanded > 4 * 1024 * 1024 * 1024) {
      throw const _Paused('累计解压量达到安全预算，已暂停');
    }
  }

  void progress() {
    if (clock.elapsedMilliseconds - lastReport < 750) return;
    lastReport = clock.elapsedMilliseconds;
    output.send({'type': 'progress', ...snapshot('running')});
  }

  Map<String, Object?> snapshot(String state) => {
    'state': state,
    'imported': imported,
    'duplicates': duplicates,
    'rejected': rejected,
    'errors': errors,
    'nested': nested,
    'current': current,
    'message': lastError.isEmpty ? null : lastError,
    'decompressed': decompressed,
  };
  Future<void> flush() async {
    if (batch.isEmpty) {
      await flushSkipped();
      return;
    }
    final staged = Stopwatch()..start();
    try {
      for (final entry in pendingWrites.entries) {
        File(entry.key).writeAsBytesSync(entry.value, flush: true);
      }
    } catch (e, st) {
      output.send({
        'type': 'failure',
        'name': current,
        'error': e.toString(),
        'stack': st.toString(),
        'stage': 'stage-files',
      });
      throw const _CommitFailure();
    }
    timing.update(
      'stage_ms',
      (n) => n + staged.elapsedMilliseconds,
      ifAbsent: () => staged.elapsedMilliseconds,
    );
    output.send({'type': 'batch', 'items': List.of(batch)});
    final dbWait = Stopwatch()..start();
    await waitAck();
    timing.update(
      'prepare_db_ms',
      (n) => n + dbWait.elapsedMilliseconds,
      ifAbsent: () => dbWait.elapsedMilliseconds,
    );
    final renamed = Stopwatch()..start();
    try {
      for (final item in batch) {
        final dir = p.dirname((item['row'] as Map)['path'] as String);
        if (createdDirectories.add(dir))
          await Directory(dir).create(recursive: true);
      }
      for (final item in batch) {
        final row = item['row'] as Map;
        final target = row['path'] as String;
        if (checkedDirectories.add(p.dirname(target)))
          _checkTarget(root, target);
        if (item['existing'] != true)
          File(item['part'] as String).renameSync(target);
        if (item['metadata'] == true) writeSubtitleMetadata(root, row);
      }
    } catch (e, st) {
      output.send({
        'type': 'failure',
        'name': current,
        'error': e.toString(),
        'stack': st.toString(),
        'stage': 'commit-files',
      });
      // A commit failure is a job-level interruption. Never count it once for
      // every subsequent ZIP entry while retaining the poisoned batch.
      throw const _CommitFailure();
    }
    timing.update(
      'publish_files_ms',
      (n) => n + renamed.elapsedMilliseconds,
      ifAbsent: () => renamed.elapsedMilliseconds,
    );
    output.send({
      'type': 'committed',
      'items': List.of(batch),
      'checkpoint_blocked': _checkpointBlocked,
    });
    dbWait.reset();
    final counts = await waitAck();
    timing.update(
      'commit_db_ms',
      (n) => n + dbWait.elapsedMilliseconds,
      ifAbsent: () => dbWait.elapsedMilliseconds,
    );
    if (counts != null) {
      imported = counts['imported'] as int;
      duplicates = counts['duplicates'] as int;
    }
    batch.clear();
    pendingWrites.clear();
    batchBytes = 0;
    lastCheck = -100;
    await flushSkipped();
  }

  Future<void> finish(String state, [String? error]) async {
    if (error != null) lastError = error;
    await flush();
    output.send({
      'type': 'metrics',
      'decompressed': decompressed,
      'write_mode': 'durable-files',
      'elapsed_ms': clock.elapsedMilliseconds,
      'failure_kinds': failureKinds,
      'timing': timing,
    });
    output.send({'type': 'done', ...snapshot(state)});
  }

  Future<void> run() async {
    var inputBytes = 0;
    final inputs = (options['paths'] as List).cast<String>();
    for (sourceIndex = 0; sourceIndex < inputs.length; sourceIndex++) {
      final path = inputs[sourceIndex];
      _canCheckpoint =
          FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.directory;
      if (checkpoint != null && sourceIndex < (checkpoint!['source'] as int))
        continue;
      if (checkpoint != null &&
          sourceIndex == checkpoint!['source'] &&
          (checkpoint!['stack'] as List).isEmpty)
        continue;
      check();
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        await folder(Directory(path), path);
      } else if (type == FileSystemEntityType.file) {
        inputBytes += File(path).lengthSync();
        if (inputBytes > 2 * 1024 * 1024 * 1024) {
          throw const _Paused('输入超过 2GiB 安全预算，已提交部分保留');
        }
        if (p.extension(path).toLowerCase() == '.zip') {
          await zip(path, workKeyInPath(path), 0, '');
        } else {
          await subtitle(
            File(path),
            p.basename(path),
            workKeyInPath(path),
            cursor: {'source': sourceIndex, 'stack': <int>[]},
          );
        }
      } else {
        errors++;
        lastError = '输入路径不可读：${p.basename(path)}';
      }
    }
    await finish(errors > 0 ? 'partial' : 'completed');
  }

  Future<void> folder(Directory dir, String base) async {
    await for (final entity in dir.list(followLinks: false)) {
      check();
      if (p.basename(entity.path).startsWith('.')) continue;
      if (entity is Directory) {
        await folder(entity, base);
      } else if (entity is File &&
          (isSubtitleFileName(entity.path) ||
              p.extension(entity.path).toLowerCase() == '.txt')) {
        await subtitle(
          entity,
          p.relative(entity.path, from: base),
          workKeyInPath(entity.path),
        );
      } else if (entity is File &&
          p.extension(entity.path).toLowerCase() == '.zip') {
        await zip(entity.path, workKeyInPath(entity.path), 0, '');
      }
    }
  }

  Future<void> zip(
    String path,
    String? inherited,
    int depth,
    String container, [
    List<int> stack = const [],
    Uint8List? memory,
  ]) async {
    check();
    if (depth > 8) {
      rejected++;
      lastError = '嵌套超过 8 层：${p.basename(path)}';
      return;
    }
    SubtitleZipReader? reader;
    try {
      reader = memory == null
          ? SubtitleZipReader(path)
          : SubtitleZipReader.bytes(memory);
      var startIndex = 0;
      if (checkpoint != null && checkpoint!['source'] == sourceIndex) {
        final saved = (checkpoint!['stack'] as List).cast<int>();
        final prefix =
            stack.length <= saved.length &&
            List.generate(
              stack.length,
              (i) => i,
            ).every((i) => stack[i] == saved[i]);
        if (prefix && stack.length < saved.length) {
          startIndex =
              saved[stack.length] + (stack.length == saved.length - 1 ? 1 : 0);
        }
      }
      for (final entry in reader.entriesFrom(startIndex)) {
        final position = [...stack, entry.index];
        if (_skipPosition(position)) continue;
        check();
        if (++seen > 250000) throw const _Paused('条目总数达到安全预算，已暂停');
        final safe = sanitizeArchivePath(entry.name, maxLength: 8192);
        if (safe == null || entry.isLink) {
          rejected++;
          lastError = '路径或链接被拒绝：${entry.name}';
          continue;
        }
        if (entry.isDirectory ||
            safe.split('/').any((s) => s.startsWith('.') || s == '__MACOSX')) {
          continue;
        }
        current = safe;
        final ext = p.extension(safe).toLowerCase();
        final work = workKeyInPath(safe) ?? inherited;
        if (ext == '.zip') {
          final temp = p.join(staging, 'nested-$depth.zip.part');
          var reserved = 0;
          try {
            Uint8List? nestedBytes;
            if (entry.uncompressed <= 16 * 1024 * 1024 &&
                nestedMemory + entry.uncompressed <= 32 * 1024 * 1024) {
              nestedBytes = reader.readBytes(
                entry,
                maxBytes: 16 * 1024 * 1024,
                account: account,
                checkCancelled: check,
              );
              reserved = nestedBytes.length;
              nestedMemory += reserved;
            } else {
              reader.extract(
                entry,
                temp,
                maxBytes: 512 * 1024 * 1024,
                account: account,
                checkCancelled: check,
              );
            }
            nested++;
            await zip(
              temp,
              work,
              depth + 1,
              '$container/${p.withoutExtension(safe)}',
              position,
              nestedBytes,
            );
          } on _CommitFailure {
            rethrow;
          } on _Paused {
            rethrow;
          } catch (e, st) {
            failure(safe, e, st);
          } finally {
            nestedMemory -= reserved;
            if (File(temp).existsSync()) File(temp).deleteSync();
          }
        } else if (isSubtitleFileName(safe) || ext == '.txt') {
          try {
            final window =
                '$sourceIndex:${stack.join('.')}:${entry.index ~/ 256}';
            if (options['has_receipts'] == true && _receiptWindow != window) {
              final from = entry.index ~/ 256 * 256;
              final keys = [
                for (var i = from; i < (from + 256).clamp(0, reader.count); i++)
                  '$sourceIndex:${[...stack, i].join('.')}',
              ];
              output.send({'type': 'lookup', 'positions': keys});
              _receipts = Map<String, Object?>.from(await waitAck() ?? {});
              _receiptWindow = window;
            }
            final receipt =
                _receipts['$sourceIndex:${position.join('.')}'] as Map?;
            if (receipt != null) {
              final file = File(receipt['path'] as String);
              if (file.existsSync() && file.lengthSync() == receipt['size']) {
                _skipped++;
                _skippedCursor = _canCheckpoint
                    ? {'source': sourceIndex, 'stack': position}
                    : null;
                if (_skipped >= 256 && batch.isEmpty) await flushSkipped();
                progress();
                continue;
              }
            }
            decompressed++;
            final bytes = reader.readBytes(
              entry,
              maxBytes: 8 * 1024 * 1024,
              account: account,
              checkCancelled: check,
            );
            await subtitle(
              null,
              safe,
              work,
              suppliedBytes: bytes,
              cursor: _canCheckpoint
                  ? {'source': sourceIndex, 'stack': position}
                  : null,
            );
          } on _CommitFailure {
            rethrow;
          } on _Paused {
            rethrow;
          } catch (e, st) {
            failure(safe, e, st);
          }
        } else {
          rejected++;
        }
        progress();
      }
    } on _CommitFailure {
      rethrow;
    } on _Paused {
      rethrow;
    } catch (e, st) {
      failure(p.basename(path), e, st);
    } finally {
      reader?.close();
    }
  }

  bool _skipPosition(List<int> position) {
    if (checkpoint == null || checkpoint!['source'] != sourceIndex)
      return false;
    final saved = (checkpoint!['stack'] as List).cast<int>();
    for (var i = 0; i < position.length && i < saved.length; i++) {
      if (position[i] < saved[i]) return true;
      if (position[i] > saved[i]) return false;
    }
    return position.length == saved.length;
  }

  Future<void> subtitle(
    File? source,
    String relative,
    String? work, {
    bool consume = false,
    Map<String, Object?>? cursor,
    List<int>? suppliedBytes,
  }) async {
    check();
    current = relative;
    final size = suppliedBytes?.length ?? source!.lengthSync();
    if (size == 0 || size > 8 * 1024 * 1024) {
      rejected++;
      if (consume) source?.deleteSync();
      return;
    }
    if (batch.isNotEmpty && batchBytes + size > 2 * 1024 * 1024) await flush();
    final bytes = suppliedBytes ?? source!.readAsBytesSync();
    final text = decodeTextWithFallback(bytes);
    final lyrics = text == null
        ? null
        : parseSubtitle(text, filePath: relative);
    if (lyrics == null || lyrics.isEmpty) {
      rejected++;
      lastError = '无有效时间轴：$relative';
      if (consume) source?.deleteSync();
      return;
    }
    // TXT with a real time axis is normalized to LRC; plain readme is rejected.
    final txt = p.extension(relative).toLowerCase() == '.txt';
    final name = txt
        ? '${p.basenameWithoutExtension(relative)}.lrc'
        : p.basename(relative);
    final payload = txt ? utf8.encode(lyrics.toLrc()) : bytes;
    final contentHash = sha256.convert(payload).toString();
    final logicalPath = _logicalSubtitlePath(relative, work, name);
    final hasLogicalDirectory = logicalPath != '${work ?? '待关联'}/$name';
    var rel = subtitleAssetRelativePath(
      work,
      name,
      contentHash,
      logicalPath: hasLogicalDirectory ? logicalPath : null,
    ).replaceAll(r'\', '/');
    final legacy = p.join(work ?? '待关联', '版本', contentHash, name);
    final assets = assetsIn(p.join(root, work ?? '待关联', '版本'));
    if (!hasLogicalDirectory &&
        assets.contains(contentHash) &&
        !requiresShortSubtitleName(name) &&
        File(p.join(root, legacy)).existsSync())
      rel = legacy;
    final target = p.join(root, rel);
    if (checkedDirectories.add(p.dirname(target))) _checkTarget(root, target);
    final dest = File(target);
    final exists = assets.contains(p.basename(target)) && dest.existsSync();
    if (exists) {
      if (dest.lengthSync() != payload.length ||
          sha256.convert(dest.readAsBytesSync()).toString() != contentHash) {
        throw StateError('已有版本内容不符：$name');
      }
    }
    final itemKey = sha256.convert(utf8.encode('$rel|$contentHash')).toString();
    if (batch.any((item) => item['key'] == itemKey)) {
      if (consume) source?.deleteSync();
      return;
    }
    final part = File(p.join(staging, '$itemKey.part'));
    if (!exists) {
      written += payload.length;
      if (written > 1024 * 1024 * 1024) {
        throw const _Paused('字幕输出达到 1GiB 预算，已暂停');
      }
      if (consume && !txt) {
        source!.renameSync(part.path);
      } else {
        pendingWrites[part.path] = payload;
      }
    }
    final row = <String, Object?>{
      'path': target,
      'name': name,
      'original_name': name,
      'directory': work ?? '待关联',
      'relative_path': logicalPath,
      'size_bytes': payload.length,
      'modified_at': exists
          ? dest.lastModifiedSync().millisecondsSinceEpoch
          : DateTime.now().millisecondsSinceEpoch,
      'source': 'library',
      'work_key': work,
      'match_key': subtitleMatchKey(name),
      'extension': p.extension(name).toLowerCase(),
      'content_hash': contentHash,
      'library_root': root,
    };
    batch.add({
      'key': itemKey,
      'existing': exists,
      if (cursor != null) 'cursor': cursor,
      'row': row,
      'part': part.path,
      if (requiresShortSubtitleName(name) || hasLogicalDirectory)
        'metadata': true,
      'receipt_source': options['receipt_source'],
    });
    assets.add(p.basename(target));
    if (consume && source != null && source.existsSync()) source.deleteSync();
    batchBytes += payload.length;
    if (batch.length >= 512 || batchBytes >= 2 * 1024 * 1024) await flush();
    progress();
  }
}

Future<List<Map<String, Object?>>> _inputIdentities(
  List<String> paths, {
  bool legacy = false,
}) async {
  final result = <Map<String, Object?>>[];
  for (final path in paths) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      final file = File(path);
      final stat = await file.stat();
      String signature;
      if (!legacy && p.extension(path).toLowerCase() == '.zip') {
        final reader = SubtitleZipReader(path);
        try {
          final input = file.openSync();
          final pieces = <int>[];
          try {
            for (final offset in {
              0,
              (stat.size ~/ 2 - 32768).clamp(0, stat.size),
              (stat.size - 65536).clamp(0, stat.size),
            }) {
              input.setPositionSync(offset);
              pieces.addAll(
                input.readSync((stat.size - offset).clamp(0, 65536)),
              );
            }
            input.setPositionSync(reader.directoryOffset);
            pieces.addAll(input.readSync(reader.directoryLength));
          } finally {
            input.closeSync();
          }
          signature = sha256.convert(pieces).toString();
        } finally {
          reader.close();
        }
      } else {
        signature = await _hashFile(file);
      }
      result.add({
        'path': path,
        'bytes': file.lengthSync(),
        if (!legacy) ...{
          'version': 2,
          'modified': stat.modified.microsecondsSinceEpoch,
        },
        'sha256': signature,
      });
    } else {
      result.add({'path': path, 'kind': type.toString()});
    }
  }
  return result;
}

Future<List<Map<String, Object?>>> _identitiesInBackground(
  List<String> paths, {
  bool legacy = false,
}) => Isolate.run(() => _inputIdentities(paths, legacy: legacy));

Future<bool> _verifyAssets(List<Map<String, Object?>> assets) => Isolate.run(
  () => assets.every((r) {
    final row = jsonDecode(r['payload'] as String)['row'] as Map;
    final file = File(row['path'] as String);
    return r['indexed_path'] != null &&
        file.existsSync() &&
        file.lengthSync() == row['size_bytes'];
  }),
);

String _logicalSubtitlePath(String relative, String? work, String name) {
  final parts = relative.replaceAll(r'\', '/').split('/');
  var start = 0;
  for (var i = 0; i < parts.length - 1; i++) {
    if (work != null && canonicalWorkKey(parts[i]) == canonicalWorkKey(work))
      start = i + 1;
  }
  final tail = [...parts.sublist(start, parts.length - 1), name];
  return [work ?? '待关联', ...tail].join('/');
}
