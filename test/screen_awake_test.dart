import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/screen_awake_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放时屏幕常亮（T-A07）：`开关 && 有曲目` 语义、幂等、失败重试、持久化。
///
/// 这些用例是**照实现的真实状态机**写的：`_lastApplied` 初值为 null，
/// 所以冷启动后第一次 sync 会确定性地下发一次 false（而不是"什么都不做"）。
/// 这一条要写出来，不然改幂等守卫的人不知道它是刻意如此。
void main() {
  final calls = <bool>[];

  setUp(() async {
    calls.clear();
    ScreenAwakeService.debugReset();
    ScreenAwakeService.applier = (want) async => calls.add(want);
    SharedPreferences.setMockInitialValues({});
    await ScreenAwakeService.load();
  });

  group('下发条件', () {
    test('冷启动第一次 sync 确定性下发 false（_lastApplied 未知时不跳过）', () async {
      await ScreenAwakeService.sync(hasTrack: true);
      expect(calls, [false]);
    });

    test('开着设置且有曲目才常亮；曲目结束立即释放', () async {
      await ScreenAwakeService.sync(hasTrack: true); // 下发 false
      await ScreenAwakeService.setEnabled(true);
      expect(calls, [false, true]);
      calls.clear();
      await ScreenAwakeService.sync(hasTrack: true);
      expect(calls, isEmpty, reason: '同值被幂等守卫吃掉，不重复过平台通道');
      await ScreenAwakeService.sync(hasTrack: false);
      expect(calls, [false]);
    });

    test('开着设置但没有曲目 → 不会凭空常亮', () async {
      await ScreenAwakeService.setEnabled(true);
      expect(
        calls.where((c) => c),
        isEmpty,
        reason: 'want = enabled && hasTrack = false',
      );
      await ScreenAwakeService.sync(hasTrack: true);
      expect(calls.last, isTrue, reason: '曲目出现后才真正开');
    });

    test('关开关立刻释放，不等当前曲播完', () async {
      await ScreenAwakeService.setEnabled(true);
      await ScreenAwakeService.sync(hasTrack: true);
      expect(calls.last, isTrue);
      calls.clear();
      await ScreenAwakeService.setEnabled(false);
      expect(calls, [false]);
    });

    test('常亮只看"有没有曲目"，不看是否在播（暂停不熄屏）', () async {
      // sync 的入参里根本没有 isPlaying —— 这条断言锁住这个口径：
      // 哪天有人加个 isPlaying 条件，就会变成"一暂停屏幕就黑"。
      expect(ScreenAwakeService.sync(hasTrack: true), isA<Future<void>>());
      await ScreenAwakeService.setEnabled(true);
      calls.clear();
      await ScreenAwakeService.sync(hasTrack: true);
      expect(calls, isEmpty); // 仍开着，没有因为"没在播"而关掉
    });

    test('release() 必定下发 false（退出时不挂着常亮）', () async {
      await ScreenAwakeService.setEnabled(true);
      await ScreenAwakeService.sync(hasTrack: true);
      calls.clear();
      await ScreenAwakeService.release();
      expect(calls, [false]);
    });
  });

  group('失败处理', () {
    test('下发失败时不把状态记成已生效，同值也会重试', () async {
      var boom = true;
      ScreenAwakeService.applier = (want) async {
        calls.add(want);
        if (boom) throw Exception('platform channel error');
      };
      await ScreenAwakeService.setEnabled(true);
      await ScreenAwakeService.sync(hasTrack: true); // 这次抛
      final failedAt = calls.length;
      boom = false;
      await ScreenAwakeService.sync(hasTrack: true); // 同值仍要再试
      expect(
        calls.length,
        greaterThan(failedAt),
        reason: '失败后 _lastApplied 置回 null，幂等守卫不能吞掉重试',
      );
      expect(calls.last, isTrue);
    });

    test('平台异常不往上抛（不能带崩播放流程）', () async {
      ScreenAwakeService.applier = (want) async => throw Exception('boom');
      expectLater(ScreenAwakeService.sync(hasTrack: true), completes);
    });
  });

  group('偏好持久化', () {
    test('load 恢复上次设置', () async {
      SharedPreferences.setMockInitialValues({'pref_keep_screen_awake': true});
      ScreenAwakeService.debugReset();
      await ScreenAwakeService.load();
      expect(ScreenAwakeService.enabled, isTrue);
      await ScreenAwakeService.sync(hasTrack: true);
      expect(
        calls.last,
        isTrue,
        reason: 'load 后 _lastApplied 置空，第一次 sync 真下发一次',
      );
    });

    test('未设过时默认关（常亮是显式选择）', () async {
      expect(ScreenAwakeService.enabled, isFalse);
    });

    test('setEnabled 落盘，重启读得到', () async {
      await ScreenAwakeService.setEnabled(true);
      ScreenAwakeService.debugReset();
      await ScreenAwakeService.load();
      expect(ScreenAwakeService.enabled, isTrue);
    });
  });
}
