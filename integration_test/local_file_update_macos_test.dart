import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';

/// 16-bit mono PCM WAV：时长不同则字节数不同，频率不同则内容不同。
List<int> _wav({required double seconds, required double freq}) {
  const rate = 44100;
  final n = (rate * seconds).round();
  final data = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    final v = (math.sin(2 * math.pi * freq * i / rate) * 8000).round();
    data.setInt16(i * 2, v, Endian.little);
  }
  final header = ByteData(44);
  void ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      header.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + n * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 1, Endian.little);
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate * 2, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, n * 2, Endian.little);
  return [
    ...header.buffer.asUint8List(),
    ...data.buffer.asUint8List(),
  ];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('macOS: 同路径替换音频后扫描与播放都拿到新文件', (tester) async {
    final root = await Directory.systemTemp.createTemp('rlplayer-fileupdate-');
    AudioPlayerHandler? handler;
    LocalLibraryDatabase? db;

    await tester.runAsync(() async {
      try {
        final workRoot = Directory(p.join(root.path, 'RJ991234'));
        await workRoot.create(recursive: true);
        final audio = File(p.join(workRoot.path, '01-track.wav'));
        final original = _wav(seconds: 2, freq: 440);
        await audio.writeAsBytes(original);
        // macOS 的 setLastModifiedSync 只保留整秒：先对齐到整秒再扫描，
        // 这样后面把 mtime 改回旧值才能精确相等。
        audio.setLastModifiedSync(
          DateTime.fromMillisecondsSinceEpoch(
            ((await audio.stat()).modified.millisecondsSinceEpoch ~/ 1000) *
                1000,
          ),
        );

        // 第一次扫描：2 秒 440Hz（必须 ≥100KB，否则被 10 秒以内的小文件过滤器丢掉）
        final scanner1 = LocalLibraryScanner();
        final works1 = await scanner1.scanRoots([root.path]);
        expect(works1.length, 1);
        expect(scanner1.summary.audioFilesSeen, 1);
        expect(scanner1.summary.audioFilesChanged, 1);
        final state1 = scanner1.fileStates[audio.path]!;

        final raw = await openDatabase(p.join(root.path, 'test.sqlite'));
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 17,
          withBaseTables: true,
        );
        db = LocalLibraryDatabase.fromDatabase(raw);
        await db!.replaceAll(works1);
        await db!.saveLibraryFileStates(scanner1.fileStates.values);
        final storedWorks = await db!.queryWorks();
        final workId = storedWorks.single.id;
        var nodes = await db!.queryNodes(workId);
        final node = nodes.single;
        expect(node.filePath, audio.path);
        debugPrint('[FileUpdateTest] scan1 duration=${node.durationSeconds}');
        final persisted = await db!.loadLibraryFileStates();
        expect(persisted[audio.path]?.sampleHash, state1.sampleHash);

        // 真实播放旧文件：2 秒
        JustAudioMediaKit.ensureInitialized(macOS: true);
        handler = await AudioService.init(builder: AudioPlayerHandler.new);
        await handler!.setUserVolume(0);
        await handler!
            .playTracks([
              AudioTrack(
                id: 'file-update-test',
                title: 'track',
                source: audio.path,
              ),
            ])
            .timeout(const Duration(seconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 900));
        expect(handler!.player.playing, isTrue);
        final dur1 = handler!.player.duration;
        debugPrint('[FileUpdateTest] engine duration old=$dur1');
        expect(dur1, isNotNull);
        expect(dur1!.inMilliseconds, inInclusiveRange(1600, 2600));

        // 同路径同大小替换：2 秒 880Hz，并把 mtime 改回旧值
        final sameSize = _wav(seconds: 2, freq: 880);
        expect(sameSize.length, original.length);
        await audio.writeAsBytes(sameSize);
        // 只保留到毫秒，避免 setLastModified 丢掉亚毫秒位导致比对不等
        audio.setLastModifiedSync(
          DateTime.fromMillisecondsSinceEpoch(state1.mtimeMs),
        );
        final restored = await audio.stat();
        debugPrint(
          '[FileUpdateTest] size=${restored.size} mtimeMs='
          '${restored.modified.millisecondsSinceEpoch} old=${state1.mtimeMs}',
        );
        expect(restored.size, state1.sizeBytes);
        expect(restored.modified.millisecondsSinceEpoch, state1.mtimeMs);

        // 重新扫描：大小和 mtime 都没变，只有抽样哈希能识别
        final scanner2 = LocalLibraryScanner()
          ..knownFileStates.addAll(persisted);
        await scanner2.scanRoots([root.path]);
        debugPrint(
          '[FileUpdateTest] scan2 changed=${scanner2.summary.audioFilesChanged} '
          'unchanged=${scanner2.summary.audioFilesUnchanged}',
        );
        expect(scanner2.summary.audioFilesChanged, 1);
        expect(scanner2.summary.audioFilesUnchanged, 0);
        final state2 = scanner2.fileStates[audio.path]!;
        expect(state2.sampleHash, isNot(state1.sampleHash));
        await db!.saveLibraryFileStates(scanner2.fileStates.values);
        expect(
          (await db!.loadLibraryFileStates())[audio.path]?.sampleHash,
          state2.sampleHash,
        );

        // 同路径换成 2 秒 660Hz 的新混音，播放器重载应读到新时长并保留进度
        await audio.writeAsBytes(_wav(seconds: 3, freq: 660));
        await handler!.reloadCurrentFromDisk();
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        final dur2 = handler!.player.duration;
        final pos2 = handler!.player.position;
        debugPrint(
          '[FileUpdateTest] engine duration new=$dur2 position=$pos2 '
          'playing=${handler!.player.playing}',
        );
        expect(dur2, isNotNull);
        expect(dur2!.inMilliseconds, greaterThan(2500));
        expect(handler!.player.playing, isTrue);
        expect(pos2.inMilliseconds, greaterThan(0));
        expect(handler!.currentTrack?.source, audio.path);

        nodes = await db!.queryNodes(workId);
        expect(nodes.length, 1);
        debugPrint('[FileUpdateTest] ALL PASSED');
      } finally {
        await handler?.stop();
        await db?.close();
        if (await root.exists()) await root.delete(recursive: true);
      }
    });
  });
}
