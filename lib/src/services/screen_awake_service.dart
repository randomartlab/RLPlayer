import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 播放时屏幕常亮（T-A07）。
///
/// 做成**服务**而不是 provider 的一个字段：偏好读取方有两处（设置页开关
/// 与播放内核），而 AudioPlayerProvider 是 `ChangeNotifierProvider(create:
/// (_) => AudioPlayerProvider(handler))` 这种拿不到 context 的构造方式，
/// 互相 watch 会把 provider 依赖图绕成一圈。放一处静态状态，两边都读它。
///
/// 语义照 KikoFlu：`开关开 且 有曲目` 才常亮（`ScreenAwakeObserver` 里
/// 就是 `keepAwake && hasTrack`），不看是否在播——暂停时人往往还在看屏幕。
class ScreenAwakeService {
  static const String _enabledKey = 'pref_keep_screen_awake';

  static bool _enabled = false;

  /// 上一次真正下发给系统的值。系统调用不幂等收费（每次都过一遍平台通道），
  /// 且频繁重复调用在部分 ROM 上会闪一下屏幕，所以同值直接跳过。
  static bool? _lastApplied;

  /// 实际下发方。默认走 wakelock_plus（插件自带 toggle(bool)）；
  /// 单测注入替身，不碰平台通道。
  @visibleForTesting
  static Future<void> Function(bool) applier = _wakelockApplier;

  static Future<void> _wakelockApplier(bool want) async {
    await WakelockPlus.toggle(enable: want);
  }

  static bool get enabled => _enabled;

  /// 冷启动恢复偏好。**必须在播放内核建立前调用**，否则首帧的 sync 会按
  /// 默认值（关）下发，表现为"设置里开着，刚进 App 时不常亮"。
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_enabledKey) ?? false;
    _lastApplied = null; // 强制下一次 sync 真正下发一次。
  }

  static Future<void> setEnabled(bool value) async {
    _enabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
    // 关掉开关时立刻释放：否则用户关了设置，屏幕还得亮到当前曲播完。
    await _apply(value && _hasTrack);
  }

  static bool _hasTrack = false;

  /// 由播放内核在曲目/状态变化时调用。
  static Future<void> sync({required bool hasTrack}) async {
    _hasTrack = hasTrack;
    await _apply(_enabled && hasTrack);
  }

  static Future<void> _apply(bool want) async {
    if (_lastApplied == want) return;
    _lastApplied = want;
    try {
      await applier(want);
    } catch (e) {
      // 平台侧失败不能把播放流程带崩；但要把 `_lastApplied` 留成"未确定"，
      // 否则下一次同值调用会被幂等守卫吃掉，实际状态与界面不一致。
      _lastApplied = null;
      debugPrint('[ScreenAwake] 下发失败：$e');
    }
  }

  /// 退出时释放，避免 App 已关而屏幕仍被挂着常亮。
  static Future<void> release() async {
    _hasTrack = false;
    await _apply(false);
  }

  @visibleForTesting
  static void debugReset() {
    _enabled = false;
    _hasTrack = false;
    _lastApplied = null;
  }
}
