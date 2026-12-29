import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/services/playback_session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放会话持久化（E-B03）的离线回归：长册被系统杀掉后必须能恢复队列与进度。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PlaybackSnapshot', () {
    test('落盘 → 读回：队列/序号/进度/归属键全部保真', () async {
      final store = PlaybackSessionStore();
      final snapshot = PlaybackSnapshot(
        queue: const [
          AudioTrack(id: 'RJ1-a', title: '第一轨', source: '/sdcard/a.flac'),
          AudioTrack(id: 'RJ1-b', title: '第二轨', source: '/sdcard/b.mp3'),
        ],
        index: 1,
        positionMs: 1234567,
        ownerKey: 'local',
      );
      await store.save(snapshot);

      final restored = await store.load();
      expect(restored, isNotNull);
      expect(restored!.queue.length, 2);
      expect(restored.index, 1);
      expect(restored.positionMs, 1234567);
      expect(restored.queue[1].source, '/sdcard/b.mp3');
      expect(restored.queue[0].title, '第一轨');
    });

    test('rjCode 一起落盘（T-A11：冷启动恢复后播放页还得能标记进度）', () async {
      // 丢了这一字段的话，"杀掉进程重开 → 点标记"会发现没作品号可写，
      // 只能弹「未识别 RJ 号」，而队列看起来一切正常。
      final store = PlaybackSessionStore();
      await store.save(
        PlaybackSnapshot(
          queue: const [
            AudioTrack(
              id: 'RJ2-a',
              title: '第一轨',
              source: '/sdcard/a.flac',
              rjCode: 'RJ1234567',
            ),
          ],
          index: 0,
          positionMs: 10,
          ownerKey: 'local',
        ),
      );
      final restored = await store.load();
      expect(restored!.queue.single.rjCode, 'RJ1234567');
    });

    test('旧版本存档（无 rjCode 键）仍能读回，不抛坏数据', () async {
      SharedPreferences.setMockInitialValues({
        // 键名必须是 playback_session_v1（store 里的 _key），写错的话
        // load 直接读不到东西，测的就不是"旧存档兼容"而是我的假设有 bug。
        'playback_session_v1': jsonEncode({
          'queue': [
            {'id': 'x', 'title': '旧', 'source': '/sdcard/x.mp3'},
          ],
          'index': 0,
          'positionMs': 5,
          'ownerKey': 'local',
        }),
      });
      final restored = await PlaybackSessionStore().load();
      expect(restored, isNotNull);
      expect(restored!.queue.single.rjCode, isNull);
    });

    test('在线流会话归属键独立，恢复不会混进本地队列', () async {
      final store = PlaybackSessionStore();
      await store.save(
        PlaybackSnapshot(
          queue: const [
            AudioTrack(id: 'w1', title: '在线', source: 'https://x/y.mp3'),
          ],
          index: 0,
          positionMs: 10,
          ownerKey: 'online',
        ),
      );
      final restored = await store.load();
      expect(restored!.ownerKey, 'online');
    });

    test('clear 之后 load 返回 null（自然播完/主动停止不留会话）', () async {
      final store = PlaybackSessionStore();
      await store.save(
        PlaybackSnapshot(
          queue: const [AudioTrack(id: 'a', title: 't', source: '/x')],
          index: 0,
          positionMs: 1,
          ownerKey: 'local',
        ),
      );
      await store.clear();
      expect(await store.load(), isNull);
    });

    test('脏 JSON 不炸：解析失败一律当无会话', () async {
      SharedPreferences.setMockInitialValues({
        'playback_session_v1': '{"queue":',
      });
      final store = PlaybackSessionStore();
      expect(await store.load(), isNull);
    });

    test('空队列不落恢复价值（queue 为空 → null）', () async {
      SharedPreferences.setMockInitialValues({
        'playback_session_v1': jsonEncode({
          'queue': <String>[],
          'index': 0,
          'positionMs': 0,
        }),
      });
      final store = PlaybackSessionStore();
      expect(await store.load(), isNull);
    });

    test('并发 save 串行化：最后一次写入决定结果', () async {
      final store = PlaybackSessionStore();
      final writes = [
        PlaybackSnapshot(
          queue: const [AudioTrack(id: 'A', title: 'A', source: '/a')],
          index: 0,
          positionMs: 100,
          ownerKey: 'local',
        ),
        PlaybackSnapshot(
          queue: const [AudioTrack(id: 'B', title: 'B', source: '/b')],
          index: 2,
          positionMs: 200,
          ownerKey: 'local',
        ),
      ];
      await Future.wait(writes.map(store.save));
      final restored = await store.load();
      expect(restored!.queue.first.id, 'B');
      expect(restored.index, 2);
    });
  });
}
