import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/library_directory_watcher.dart';
import 'package:path/path.dart' as p;

void main() {
  test('新建子目录里的音频文件会被上报为触碰路径', () async {
    final root = await Directory.systemTemp.createTemp('kiko_watch_test_');
    final touched = Completer<Set<String>>();
    final watcher = LibraryDirectoryWatcher(
      onTouched: (paths) {
        if (!touched.isCompleted) touched.complete(paths);
      },
    );
    watcher.watchAll([root.path]);
    // 给监听一点时间挂好，再建新目录和文件（模拟新增版本目录）。
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final sub = Directory(p.join(root.path, 'RJ990001'));
    await sub.create();
    final audio = File(p.join(sub.path, '01_take.wav'));
    await audio.writeAsBytes(List<int>.filled(64, 0));
    final paths = await touched.future.timeout(const Duration(seconds: 5));
    expect(paths.any((x) => p.equals(x, audio.path)), isTrue);
    watcher.dispose();
    await root.delete(recursive: true);
  });

  test('作品目录里后来落下的封面/插画图片会被上报', () async {
    final root = await Directory.systemTemp.createTemp('kiko_watch_image_');
    final touched = Completer<Set<String>>();
    final watcher = LibraryDirectoryWatcher(
      onTouched: (paths) {
        if (!touched.isCompleted) touched.complete(paths);
      },
    );
    watcher.watchAll([root.path]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final image = File(p.join(root.path, 'illust01.jpg'));
    await image.writeAsBytes(List<int>.filled(32, 1));
    final paths = await touched.future.timeout(const Duration(seconds: 5));
    expect(paths.any((x) => p.equals(x, image.path)), isTrue);
    watcher.dispose();
    await root.delete(recursive: true);
  });
}
