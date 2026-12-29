import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../models/online_models.dart';
import 'online_file_paths.dart';
import 'work_identity.dart';
import 'resumable_download.dart';

enum DownloadStatus { queued, running, completed, failed, cancelled }

class DownloadTask {
  DownloadTask({
    required this.workId,
    required this.workTitle,
    required this.fileName,
    required this.url,
    required this.relativePath,
    required this.rootPath,
    required this.workCode,
    this.expectedSize,
    this.nodeHash,
    this.status = DownloadStatus.queued,
    this.progress = 0,
    this.error,
    this.digest,
    this.modifiedMicros,
    this.headers = const {},
  });
  final int workId;
  final String workTitle, fileName, url, relativePath, rootPath, workCode;
  final int? expectedSize;
  final Map<String, String> headers;
  final String? nodeHash;
  DownloadStatus status;
  double progress;
  int receivedBytes = 0;
  String? error, digest;
  int? modifiedMicros;
  String get workDirName => workCode;
  Map<String, dynamic> toJson() => {
    'workId': workId,
    'workTitle': workTitle,
    'fileName': fileName,
    'url': url,
    'headers': headers,
    'relativePath': relativePath,
    'rootPath': rootPath,
    'workCode': workCode,
    'expectedSize': expectedSize,
    'nodeHash': nodeHash,
    'status': status.name,
    'digest': digest,
    'modifiedMicros': modifiedMicros,
    'receivedBytes': receivedBytes,
  };
  factory DownloadTask.fromJson(Map<String, dynamic> j) => DownloadTask(
    workId: j['workId'] as int,
    workTitle: j['workTitle'] as String,
    fileName: j['fileName'] as String,
    url: j['url'] as String,
    relativePath: safeDownloadPath(j['relativePath'] as String),
    rootPath: j['rootPath'] as String,
    workCode: j['workCode'] as String,
    headers: Map<String, String>.from(j['headers'] as Map? ?? {}),
    expectedSize: j['expectedSize'] as int?,
    nodeHash: j['nodeHash'] as String?,
    status: DownloadStatus.values.byName(j['status'] as String),
    digest: j['digest'] as String?,
    modifiedMicros: j['modifiedMicros'] as int?,
  )..receivedBytes = (j['receivedBytes'] as int?) ?? 0;
}

class DownloadWork {
  DownloadWork({
    required this.id,
    required this.rootPath,
    required this.metadata,
    required this.paths,
    this.localWorkId,
    this.importError,
  });
  final int id;
  final String rootPath;
  final Map<String, dynamic> metadata;
  final Set<String> paths;
  int? localWorkId;
  String? importError;
  Map<String, dynamic> toJson() => {
    'id': id,
    'rootPath': rootPath,
    'metadata': metadata,
    'paths': paths.toList(),
    'localWorkId': localWorkId,
  };
}

/// Durable file queue. A work is published only after all expected files pass
/// validation, metadata is atomically written and the targeted DB import succeeds.
class DownloadService {
  DownloadService({required this.downloadRoot, Dio? client})
    : _dio =
          client ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 60),
            ),
          );
  final String downloadRoot;
  final Dio _dio;
  static const maxConcurrent = 2;
  bool playbackActive = false;
  void setPlaybackActive(bool value) {
    if (playbackActive == value) return;
    playbackActive = value;
    scheduleMicrotask(_pump);
  }

  final List<DownloadTask> _queue = [];
  final Map<int, DownloadWork> _works = {};
  final Map<DownloadTask, CancelToken> _running = {};
  final Set<int> _publishing = {};
  final List<VoidCallback> _listeners = [];
  bool _closed = false;
  Future<void> _writes = Future.value();
  Future<void>? _initialization;
  Future<int> Function(String path, String root)? onWorkReady;
  Future<int?> Function(String path)? findLocalWorkId;
  List<DownloadTask> get tasks => List.unmodifiable(_queue);
  List<DownloadWork> get works => List.unmodifiable(_works.values);
  DownloadWork? workFor(int id) => _works[id];
  int get activeCount => _running.length;
  bool get isIdle =>
      _running.isEmpty &&
      !_queue.any((t) => t.status == DownloadStatus.queued) &&
      _publishing.isEmpty;
  String workRoot(DownloadTask task) => task.rootPath;
  Set<int> completedWorkIds() => _works.values
      .where((w) => w.localWorkId != null)
      .map((w) => w.id)
      .toSet();
  void addListener(VoidCallback listener) => _listeners.add(listener);
  void removeListener(VoidCallback listener) => _listeners.remove(listener);
  void _notify() {
    if (!_closed)
      for (final listener in List<VoidCallback>.of(_listeners)) {
        listener();
      }
  }

  File get _state => File(p.join(downloadRoot, '.rlplayer-downloads.json'));

  Future<void> initialize() =>
      _initialization ??= _restore().catchError((Object e) {
        _initialization = null;
        throw e;
      });
  Future<void> _restore() async {
    _queue.clear();
    _works.clear();
    await Directory(downloadRoot).create(recursive: true);
    if (await _state.exists()) {
      final data =
          jsonDecode(await _state.readAsString()) as Map<String, dynamic>;
      for (final value in (data['works'] as List? ?? [])) {
        final j = Map<String, dynamic>.from(value as Map);
        final root = j['rootPath'] as String;
        if (!p.isWithin(downloadRoot, root))
          throw const FormatException('下载记录目录异常');
        final w = DownloadWork(
          id: j['id'] as int,
          rootPath: root,
          metadata: Map<String, dynamic>.from(j['metadata'] as Map),
          paths: (j['paths'] as List)
              .cast<String>()
              .map(safeDownloadPath)
              .toSet(),
          localWorkId: j['localWorkId'] as int?,
        );
        _works[w.id] = w;
      }
      for (final value in (data['tasks'] as List? ?? [])) {
        final task = DownloadTask.fromJson(
          Map<String, dynamic>.from(value as Map),
        );
        if (!p.isWithin(downloadRoot, task.rootPath))
          throw const FormatException('下载文件目录异常');
        if (task.status == DownloadStatus.running)
          task.status = DownloadStatus.queued;
        if (task.status == DownloadStatus.completed) {
          final target = File(p.join(task.rootPath, task.relativePath));
          if (!await target.exists() ||
              await target.length() != task.receivedBytes ||
              task.digest == null ||
              (task.modifiedMicros !=
                      (await target.stat()).modified.microsecondsSinceEpoch &&
                  (await sha256.bind(target.openRead()).first).toString() !=
                      task.digest)) {
            task.status = DownloadStatus.queued;
            _works[task.workId]?.localWorkId = null;
          }
        }
        _queue.add(task);
      }
    }
    if (onWorkReady != null) {
      for (final work in _works.values.where((w) => w.localWorkId != null)) {
        try {
          work.localWorkId =
              await findLocalWorkId?.call(work.rootPath) ??
              await onWorkReady!(work.rootPath, downloadRoot);
        } catch (_) {
          work.localWorkId = null;
          work.importError = '本地作品暂不可读，请重试入库';
        }
      }
    }
    _notify();
    _pump();
    for (final id in _works.keys) {
      unawaited(_publish(id));
    }
  }

  Future<void> _save() {
    final snapshot = jsonEncode({
      'version': 1,
      'works': _works.values.map((w) => w.toJson()).toList(),
      'tasks': _queue.map((t) => t.toJson()).toList(),
    });
    final operation = _writes.catchError((Object _) {}).then((_) async {
      final temp = File('${_state.path}.tmp');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(_state.path);
    });
    _writes = operation;
    return operation;
  }

  static Future<void> _atomicJson(String path, Object value) async {
    final file = File('$path.tmp');
    await file.writeAsString(jsonEncode(value), flush: true);
    await file.rename(path);
  }

  Future<void> enqueueWork(
    OnlineWork work,
    List<OnlineFileNode> tree,
    String Function(OnlineFileNode) urlOf, {
    String? coverUrl,
    Map<String, String> Function(String url)? headersOf,
  }) async {
    await initialize();
    if (_works[work.id]?.localWorkId != null &&
        await File(p.join(_works[work.id]!.rootPath, 'metadata.json')).exists())
      return;
    final paths = onlineFilePaths(tree);
    if (!paths.keys.any((n) => n.isAudio)) throw StateError('作品没有可下载的音频');
    final code = canonicalWorkKey(work.sourceId ?? work.rjCode) ?? work.rjCode;
    final root = p.join(downloadRoot, '${code}_${work.id}');
    final pathSet = <String>{};
    final tasks = <DownloadTask>[];
    for (final e in paths.entries) {
      if (e.key.isFolder) continue;
      final relative = e.value;
      if (relative.toLowerCase() == 'metadata.json')
        continue; // Managed metadata owns this name.
      if (!pathSet.add(relative)) throw StateError('作品内存在重复文件路径：$relative');
      final node = e.key;
      tasks.add(
        DownloadTask(
          workId: work.id,
          workTitle: work.title,
          fileName: node.title,
          url: urlOf(node),
          headers: headersOf?.call(urlOf(node)) ?? const {},
          relativePath: relative,
          rootPath: root,
          workCode: code,
          expectedSize: node.size,
          nodeHash: node.hash,
        ),
      );
    }
    if (coverUrl != null &&
        !paths.values.any(
          (v) => RegExp(
            r'\.(jpg|jpeg|png|webp)$',
            caseSensitive: false,
          ).hasMatch(v),
        )) {
      pathSet.add('cover.jpg');
      tasks.add(
        DownloadTask(
          workId: work.id,
          workTitle: work.title,
          fileName: 'cover.jpg',
          url: coverUrl,
          headers: headersOf?.call(coverUrl) ?? const {},
          relativePath: 'cover.jpg',
          rootPath: root,
          workCode: code,
        ),
      );
    }
    if (_works.containsKey(work.id) &&
        _queue.any(
          (t) =>
              t.workId == work.id &&
              (t.status == DownloadStatus.running ||
                  t.status == DownloadStatus.queued),
        ))
      return;
    // Enqueue the complete snapshot before allowing the first file to start.
    await Directory(root).create(recursive: true);
    await File(
      p.join(root, '.rlplayer-incomplete'),
    ).writeAsString('downloading', flush: true);
    final existing = {
      for (final t in _queue.where((t) => t.workId == work.id))
        t.relativePath: t,
    };
    _queue.removeWhere((t) => t.workId == work.id);
    for (final task in tasks) {
      final old = existing[task.relativePath];
      if (old?.status == DownloadStatus.completed &&
          old?.expectedSize == task.expectedSize &&
          old?.nodeHash == task.nodeHash) {
        task.digest = old!.digest;
        task.modifiedMicros = old.modifiedMicros;
        task.receivedBytes = old.receivedBytes;
      }
      _queue.add(task); // Revalidates reusable files before marking completed.
    }
    _works[work.id] = DownloadWork(
      id: work.id,
      rootPath: root,
      paths: pathSet,
      metadata: {
        'id': work.id,
        'source_id': code,
        'title': work.title,
        'circle': {'name': work.circleName},
        'vas': work.vas.map((v) => {'name': v}).toList(),
        'tags': work.tags.map((v) => {'name': v}).toList(),
        'nsfw': work.nsfw,
        'rlplayer': {'work_id': work.id, 'source_id': code, 'complete': true},
      },
    );
    await _save();
    _notify();
    _pump();
  }

  void cancel(DownloadTask task) {
    _running[task]?.cancel();
    task.status = DownloadStatus.cancelled;
    unawaited(_save().catchError((Object _) {}));
    _notify();
    _pump();
  }

  void remove(DownloadTask task) {
    if (_works[task.workId]?.localWorkId == null) {
      cancel(task);
      return;
    }
    _queue.remove(task);
    unawaited(_save().catchError((Object _) {}));
    _notify();
  }

  void clearFinished() {
    _queue.removeWhere(
      (t) =>
          t.status == DownloadStatus.completed &&
          _works[t.workId]?.localWorkId != null,
    );
    unawaited(_save().catchError((Object _) {}));
    _notify();
  }

  Future<void> retry(DownloadTask task) async {
    if (_running.containsKey(task)) return;
    task.status = DownloadStatus.queued;
    task.error = null;
    await _save();
    _notify();
    _pump();
  }

  Future<void> retryImport(int id) => _publish(id);
  void _pump() {
    if (_closed) return;
    for (final task
        in _queue.where((t) => t.status == DownloadStatus.queued).toList()) {
      if (_running.length >= (playbackActive ? 1 : maxConcurrent)) break;
      unawaited(_start(task));
    }
  }

  Future<void> _start(DownloadTask task) async {
    final cancel = CancelToken();
    _running[task] = cancel;
    task.status = DownloadStatus.running;
    task.error = null;
    task.progress = 0;
    _notify();
    final target = File(p.join(task.rootPath, task.relativePath));
    final part = File('${target.path}.part');
    try {
      await target.parent.create(recursive: true);
      if (cancel.isCancelled) return;
      var reused = false;
      if (task.digest != null && await target.exists()) {
        final actual = await target.length();
        reused =
            actual == task.receivedBytes &&
            (task.expectedSize == null ||
                task.expectedSize! <= 0 ||
                actual == task.expectedSize) &&
            (await sha256.bind(target.openRead()).first).toString() ==
                task.digest;
      }
      if (!reused) {
        var lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
        final size = await ResumableDownload(_dio).fetch(
          task.url,
          part,
          headers: task.headers,
          expectedSize: task.expectedSize,
          cancelToken: cancel,
          onProgress: (received, total) {
            task.receivedBytes = received;
            if (total > 0) task.progress = received / total;
            final now = DateTime.now();
            if (now.difference(lastNotify).inMilliseconds > 500) {
              lastNotify = now;
              _notify();
            }
          },
        );
        if (cancel.isCancelled) return;
        task.digest = (await sha256.bind(part.openRead()).first).toString();
        await part.rename(target.path);
        task.receivedBytes = size;
      }
      if (cancel.isCancelled) return;
      task.modifiedMicros =
          (await target.stat()).modified.microsecondsSinceEpoch;
      task.status = DownloadStatus.completed;
      task.progress = 1;
      await _save();
    } on DioException catch (e) {
      task.status = cancel.isCancelled
          ? DownloadStatus.cancelled
          : DownloadStatus.failed;
      task.error = e.response?.statusCode == null
          ? '连接中断，请重试'
          : '服务器返回 ${e.response?.statusCode}，请重试';
    } catch (_) {
      task.status = DownloadStatus.failed;
      task.error = '保存或校验文件失败，请检查存储空间后重试';
    } finally {
      // Keep partial bytes and their server validator for a safe retry.
      _running.remove(task);
      try {
        await _save();
      } catch (_) {
        task.status = DownloadStatus.failed;
        task.error = '下载记录未能保存，请检查存储空间';
      }
      _notify();
      _pump();
      await _publish(task.workId);
    }
  }

  Future<void> _publish(int id) async {
    final work = _works[id];
    if (_closed ||
        work == null ||
        work.localWorkId != null ||
        _publishing.contains(id))
      return;
    final tasks = _queue.where((t) => t.workId == id).toList();
    if (tasks.length != work.paths.length ||
        tasks.any((t) => t.status != DownloadStatus.completed))
      return;
    _publishing.add(id);
    _notify();
    try {
      for (final task in tasks) {
        final file = File(p.join(work.rootPath, task.relativePath));
        if (!await file.exists() || await file.length() != task.receivedBytes) {
          task.status = DownloadStatus.failed;
          task.error = '文件已变化或丢失，请重新下载';
          throw StateError('文件已变化或丢失');
        }
      }
      await _atomicJson(p.join(work.rootPath, 'metadata.json'), {
        ...work.metadata,
        'rlplayer_files': [
          for (final t in tasks)
            {
              'path': t.relativePath,
              'hash': t.nodeHash,
              'sha256': t.digest,
              'size': t.receivedBytes,
            },
        ],
      });
      final marker = File(p.join(work.rootPath, '.rlplayer-incomplete'));
      if (await marker.exists()) await marker.delete();
      final callback = onWorkReady;
      if (callback == null) throw StateError('本地库尚未就绪');
      work.localWorkId = await callback(work.rootPath, downloadRoot);
      work.importError = null;
      await _save();
    } catch (_) {
      work.importError = '文件已保存，入库尚未完成；点此重试';
    } finally {
      _publishing.remove(id);
      _notify();
    }
  }

  Future<void> close() async {
    _closed = true;
    for (final token in _running.values.toList()) {
      token.cancel();
    }
    await _writes.catchError((Object _) {});
    _listeners.clear();
  }
}
