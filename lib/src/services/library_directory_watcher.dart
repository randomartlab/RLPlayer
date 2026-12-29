import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'scan_rules.dart';

/// 目录事件监听：工作区根目录下音频文件的新建/修改/删除/改名，防抖后
/// 把受影响路径交给回调。轮询（rescanIfChanged）保留作外置卷兜底。
///
/// Android/Linux 走 inotify，macOS 走 FSEvents，Windows 走 ReadDirectoryChangesW；
/// 个别外置卷或网络挂载可能不发事件，丢失时由 4 秒轮询补上。
class LibraryDirectoryWatcher {
  LibraryDirectoryWatcher({
    required this.onTouched,
    this.debounce = const Duration(milliseconds: 300),
  });

  final void Function(Set<String> paths) onTouched;
  final Duration debounce;

  final Map<String, StreamSubscription<FileSystemEvent>> _subscriptions = {};
  Timer? _timer;
  final Set<String> _pending = {};
  // 新建/移入的子目录：inotify 对刚建立的子目录可能还来不及挂监听，
  // 里面紧随其后的文件事件会丢，所以防抖后自己枚举一遍其中的媒体文件。
  final Set<String> _pendingDirs = {};
  Set<String> _roots = {};
  bool _disposed = false;

  bool get isWatching => _subscriptions.isNotEmpty;

  /// 换根时自动取消旧订阅；传空集合停止监听。
  void watchAll(Iterable<String> roots) {
    if (_disposed) return;
    final next = roots.where((r) => r.isNotEmpty).toSet();
    if (next.length == _roots.length && next.containsAll(_roots)) return;
    _stop();
    _roots = next;
    for (final root in next) {
      try {
        final dir = Directory(root);
        if (!dir.existsSync()) continue;
        _subscriptions[root] = dir.watch(recursive: true).listen(
          _onEvent,
          onError: (Object e) {
            // 根目录被卸载/删除：这个根的订阅作废，等下次换根重建。
            final sub = _subscriptions[root];
            if (sub != null) {
              sub.cancel();
              _subscriptions.remove(root);
            }
          },
        );
      } on FileSystemException {
        // 这个根不可用，跳过；轮询仍然兜底。
      }
    }
  }

  void _onEvent(FileSystemEvent event) {
    if (_disposed) return;
    final path = event.path;
    if (path.isEmpty) return;
    final isNewDir = (event is FileSystemCreateEvent ||
            event is FileSystemMoveEvent) &&
        (event.isDirectory || p.extension(path).isEmpty);
    if (isNewDir) {
      _pendingDirs.add(path);
      _timer?.cancel();
      _timer = Timer(debounce, _flush);
      return;
    }
    final ext = p.extension(path).toLowerCase();
    // 音频、歌词/字幕、图片都算：字幕库目录新增文件要触发增量刷新，
    // 作品目录里后来落下的封面/插画也要让画面舞台重新取图。
    if (!audioExtensions.contains(ext) &&
        !subtitleExtensions.contains(ext) &&
        !imageExtensions.contains(ext) &&
        !videoExtensions.contains(ext)) {
      return;
    }
    _pending.add(path);
    _timer?.cancel();
    _timer = Timer(debounce, _flush);
  }

  static const int _maxProbedFiles = 2000;

  Future<void> _flush() async {
    if (_disposed) return;
    if (_pending.isEmpty && _pendingDirs.isEmpty) return;
    final paths = Set<String>.from(_pending);
    final dirs = Set<String>.from(_pendingDirs);
    _pending.clear();
    _pendingDirs.clear();
    for (final dir in dirs) {
      await _collectMedia(dir, paths);
    }
    if (_disposed || paths.isEmpty) return;
    onTouched(paths);
  }

  Future<void> _collectMedia(String dir, Set<String> out) async {
    try {
      await for (final entity
          in Directory(dir).list(recursive: true, followLinks: false)) {
        if (_disposed || out.length >= _maxProbedFiles) return;
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (audioExtensions.contains(ext) ||
            subtitleExtensions.contains(ext) ||
            imageExtensions.contains(ext) ||
            videoExtensions.contains(ext)) {
          out.add(entity.path);
        }
      }
    } on FileSystemException {
      // 目录在枚举前被移走/删除：没有可上报的新文件。
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _pending.clear();
    _pendingDirs.clear();
    for (final sub in _subscriptions.values) {
      sub.cancel();
    }
    _subscriptions.clear();
    _roots = {};
  }

  void dispose() {
    _disposed = true;
    _stop();
  }
}
