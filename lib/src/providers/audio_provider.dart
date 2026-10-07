import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart' show LoopMode, PlayerState;

import '../services/privacy_mode.dart';
import '../services/screen_awake_service.dart';
import '../services/floating_lyric_service.dart';
import '../widgets/player/lyric_view.dart';

import '../models/audio_track.dart';
import '../services/audio_player_service.dart';

/// 播放状态提供者（provider/ChangeNotifier 版，对齐 KikoFlu audio_provider 职责）。
///
/// M1 范围：当前音轨、播放/暂停、进度流、seek、上一曲/下一曲、迷你播放条可见性。
class AudioPlayerProvider extends ChangeNotifier with WidgetsBindingObserver {
  final AudioPlayerHandler handler;

  AudioPlayerProvider(this.handler) {
    _currentTrack = handler.currentTrack;
    _isPlaying = handler.player.playing;

    // 悬浮桌面歌词（M5）：全局歌词状态 + 位置订阅（播放器关闭后仍联动）。
    _lyricSubscriptions.addAll([
      positionStream.listen(lyricController.locateTo),
      seekEvents.listen(lyricController.locateTo),
    ]);
    lyricController.addListener(_onLyricLineChanged);

    _subscriptions.addAll([
      handler.player.playerStateStream.listen((state) {
        _currentTrack = handler.currentTrack;
        _isPlaying = state.playing;
        _syncScreenAwake();
        notifyListeners();
      }),
      handler.player.currentIndexStream.listen((_) {
        _currentTrack = handler.currentTrack;
        _syncScreenAwake();
        notifyListeners();
      }),
    ]);

    // 防社死开关一改，通知栏的标题/艺术家/封面就得立刻重发：
    // 只在切歌时刷新的话，用户拉下通知栏看到的还是旧的那一套，
    // 而这正是他关掉功能后最想马上确认的地方。
    PrivacyModeStore.instance.addListener(_onPrivacyChanged);
    _privacyUnlisten =
        () => PrivacyModeStore.instance.removeListener(_onPrivacyChanged);

    // 生命周期：切后台/被挂起立即落断点（否则被系统杀掉丢最后几分钟进度）。
    WidgetsBinding.instance.addObserver(this);
    // 冷启动恢复上次播放会话（只摆好队列与进度，不自动开播）。
    unawaited(handler.restoreSession().then((restored) {
      if (restored) {
        _currentTrack = handler.currentTrack;
        notifyListeners();
      }
    }));
  }

  /// 常亮联动（T-A07）：`开关开 且 有曲目` 才保持常亮。
  ///
  /// 故意**不看是否在播**——暂停时人往往还在盯屏幕选下一句，按 isPlaying
  /// 收掉会变成"一暂停屏幕就黑"。与 KikoFlu 的 `keepAwake && hasTrack` 同口径。
  void _syncScreenAwake() {
    unawaited(ScreenAwakeService.sync(hasTrack: _currentTrack != null));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        unawaited(handler.flushSession());
        // 常亮必须在前后台切换时收掉：它的条件是"有曲目"而不是"在前台"，
        // 不按 Home 退到后台就会一直点着屏幕（后台播完一整册 ASMR 就是
        // 几十分钟的亮屏）。这里直接下发 false，等 resumed 再按条件恢复。
        unawaited(ScreenAwakeService.release());
      case AppLifecycleState.resumed:
        _syncScreenAwake();
    }
  }

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<StreamSubscription<Duration>> _lyricSubscriptions = [];

  /// 退订防社死监听（ChangeNotifier 的 add/remove 必须是**同一个**函数
  /// 引用，所以用具名方法 tear-off 而不是就地闭包——闭包每次都是新实例，
  /// removeListener 会静默失败，留下一个永不释放的监听）。
  VoidCallback? _privacyUnlisten;

  void _onPrivacyChanged() => unawaited(handler.refreshPrivacyArtwork());

  /// 全局歌词控制器（悬浮歌词/播放器共用；播放器页面只负责填充歌词数据）。
  final LyricController lyricController = LyricController();

  /// 悬浮桌面歌词服务。
  final FloatingLyricService floatingLyric = FloatingLyricService();

  void _onLyricLineChanged() {
    unawaited(floatingLyric.pushLyric(
      _isPlaying ? lyricController.activeText : null,
    ));
  }

  AudioTrack? _currentTrack;
  bool _isPlaying = false;

  /// 迷你播放条可见性：用户下滑关闭后隐藏，新音轨载入时自动重新显示。
  bool _miniPlayerVisible = true;

  AudioTrack? get currentTrack => _currentTrack;

  /// 手动指定的字幕/歌词覆盖（T-B07：从字幕库或文件树"加载为字幕"）。
  ///
  /// 只在本会话内有效，不落盘：音轨本身的关联（lyricPath/subtitlePath）
  /// 来自扫描结果，写回去等于把用户的一次临时选择固化进库索引，
  /// 下次重扫还要处理冲突。键是音轨 id，换曲自动失效。
  final Map<String, String> _manualSubtitles = {};

  /// 当前音轨的手动字幕路径（无则 null）。
  String? manualSubtitleFor(String? trackId) =>
      trackId == null ? null : _manualSubtitles[trackId];

  /// 为某音轨指定手动字幕；[path] 为 null 或空 = 取消指定。
  void setManualSubtitle(String? trackId, String? path) {
    if (trackId == null) return;
    if (path == null || path.isEmpty) {
      _manualSubtitles.remove(trackId);
    } else {
      _manualSubtitles[trackId] = path;
    }
    notifyListeners();
  }

  /// 当前音轨时长（同步读，历史记录用）。
  Duration? get duration => handler.player.duration;

  bool get isPlaying => _isPlaying;

  bool get miniPlayerVisible => _miniPlayerVisible;

  /// 进度流：createPositionStream 本地时钟外推。
  ///
  /// 默认 positionStream 依赖平台位置事件——MuMu 等模拟器上事件不回调导致
  /// 进度/歌词冻结（音频实际在播）。此流按 playWhenReady+speed 本地推算，
  /// 平台事件缺失时依然平滑推进。
  Stream<Duration> get positionStream =>
      handler.player.createPositionStream(
        steps: 1000,
        minPeriod: const Duration(milliseconds: 50),
        maxPeriod: const Duration(milliseconds: 200),
      );

  Stream<Duration?> get durationStream => handler.player.durationStream;

  Stream<PlayerState> get playerStateStream => handler.player.playerStateStream;

  /// 进度条拖动 / seek 联动事件流：统一"定位到时刻 t"入口的触发源。
  final StreamController<Duration> _seekEvents =
      StreamController<Duration>.broadcast();

  Stream<Duration> get seekEvents => _seekEvents.stream;

  /// 立即反馈：currentTrack/迷你播放条先就位，音源加载后台进行（零感知延迟）。
  Future<void> playTracks(List<AudioTrack> tracks, {int initialIndex = 0}) async {
    _miniPlayerVisible = true;
    notifyListeners();
    await handler.playTracks(tracks, initialIndex: initialIndex);
  }

  Future<void> play() => handler.play();

  Future<void> pause() => handler.pause();

  Future<void> seek(Duration position) {
    _seekEvents.add(position);
    return handler.seek(position);
  }

  Future<void> skipToNext() => handler.skipToNext();

  Future<void> skipToPrevious() => handler.skipToPrevious();

  // ---- M5：倍速 / 循环 / 睡眠定时 / 队列 / 增益 ----

  /// 音频增益（dB，−12~+12）。
  ///
  /// 生效方式改为原生 LoudnessEnhancer（正值真放大）+ setVolume（负值衰减），
  /// 由 handler 统一实现。旧实现在此用 `setVolume(≤4.0)` + 手写泰勒级数近似
  /// dB→线性：ExoPlayer 多数设备把音量钳到 1.0，正增益**静默失效**。
  double get gainDb => handler.gainDb;

  Future<void> setGainDb(double db) async {
    await handler.setGainDb(db);
    notifyListeners();
  }

  double get speed => handler.player.speed;

  LoopMode get loopMode => handler.loopMode;

  Future<void> setSpeed(double value) => handler.setSpeed(value);

  Future<void> cycleLoopMode() {
    final next = switch (handler.loopMode) {
      LoopMode.off => LoopMode.all,
      LoopMode.all => LoopMode.one,
      LoopMode.one => LoopMode.off,
    };
    return handler.setLoopMode(next);
  }

  List<AudioTrack> get queue => handler.tracks;

  /// 当前队列序号。
  ///
  /// 不能用 `player.currentIndex`——单文件源的它恒为 0（同「点任何音轨都播
  /// 第一首」那条根因），队列弹窗的高亮因此一直钉在第一行。
  int get currentIndex => handler.currentIndex;

  Future<void> jumpTo(int index) async {
    await handler.playTracks(handler.tracks, initialIndex: index);
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      handler.reorderQueue(oldIndex, newIndex);

  Future<void> removeFromQueue(int index) => handler.removeAt(index);

  /// 睡眠定时（PRD §5.6.6）：时长模式 + 指定时刻模式 + 取消。
  Timer? _sleepTimer;
  DateTime? _sleepAt;

  /// 到点时刻（展示用）；null = 未设置。
  DateTime? get sleepAt => _sleepAt;

  /// 时长模式：[minutes] 分钟后淡出停止。
  void setSleepTimerMinutes(int minutes) {
    _sleepTimer?.cancel();
    final now = DateTime.now();
    _sleepRunningAt = now;
    _sleepDuration = Duration(minutes: minutes);
    _sleepAt = now.add(_sleepDuration!);
    _sleepTimer = Timer(_sleepDuration!, _onSleepTimeout);
    notifyListeners();
  }

  /// 指定时刻模式：24 小时制 [hour]:[minute] 到点停止。
  void setSleepTimerAt(int hour, int minute) {
    _sleepTimer?.cancel();
    var target = DateTime(
        DateTime.now().year, DateTime.now().month, DateTime.now().day,
        hour, minute);
    if (!target.isAfter(DateTime.now())) {
      target = target.add(const Duration(days: 1)); // 已过时刻 → 明天。
    }
    _sleepRunningAt = DateTime.now();
    _sleepDuration = target.difference(_sleepRunningAt!);
    _sleepAt = target;
    _sleepTimer = Timer(_sleepDuration!, _onSleepTimeout);
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepRunningAt = null;
    _sleepDuration = null;
    // 「播完当前曲」也要能一键取消，否则用户只能等它自己生效。
    handler.stopAfterCurrent = false;
    notifyListeners();
  }

  /// 定时起点与时长：用于「剩余倒计时」与「+5/+10 延长」。
  ///
  /// 只存 `_sleepAt` 算不出剩余——指定时刻模式下剩余是"到那个钟点"，
  /// 而不是"还剩多久"，延长更没基准。所以设定时同时记下这两项。
  DateTime? _sleepRunningAt;
  Duration? _sleepDuration;

  DateTime? get sleepRunningAt => _sleepRunningAt;
  Duration? get sleepDuration => _sleepDuration;

  /// 剩余时间（倒计时显示用）。未设定时返回 null。
  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return null;
    final left = at.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 是否设了「播完当前曲再停」。
  bool get sleepAfterCurrentTrack => handler.stopAfterCurrent;

  /// 播完当前曲再停（T-A03）：不计时，走内核的 completed 分支。
  void setSleepAfterCurrentTrack() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepRunningAt = null;
    _sleepDuration = null;
    handler.stopAfterCurrent = true;
    notifyListeners();
  }

  /// 在当前定时的剩余基础上再延长 [minutes] 分钟。
  ///
  /// 没有定时在跑时不退化成"设一个 N 分钟定时"——那是另一件事，
  /// 点"+10 分钟"的人以为自己在延长，实际可能凭空起了个定时。
  bool extendSleepTimer(int minutes) {
    final timer = _sleepTimer;
    final at = _sleepAt;
    if (timer == null || at == null) return false;
    timer.cancel();
    final newAt = at.add(Duration(minutes: minutes));
    _sleepAt = newAt;
    _sleepDuration = (_sleepDuration ?? Duration.zero) + Duration(minutes: minutes);
    _sleepTimer = Timer(newAt.difference(DateTime.now()), _onSleepTimeout);
    notifyListeners();
    return true;
  }

  /// 到点淡出停止（PRD 验收：睡眠定时到点淡出停止播放）。
  ///
  /// 淡出走 fadeFactor 系数而不是直接 setVolume：旧实现淡出完 `setVolume(1.0)`
  /// 会把用户设的音频增益一起冲掉。
  Future<void> _onSleepTimeout() async {
    _sleepTimer = null;
    _sleepAt = null;
    const steps = 10;
    for (var i = steps; i >= 1; i--) {
      await handler.setFadeFactor(i / steps);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    await pause();
    await handler.setFadeFactor(1.0); // 恢复增益与音量。
    notifyListeners();
  }

  /// 迷你播放条下滑关闭：停止播放并移除通知栏（PRD §5.3）。
  Future<void> dismissMiniPlayer() async {
    _miniPlayerVisible = false;
    notifyListeners();
    await handler.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacyUnlisten?.call();
    _sleepTimer?.cancel();
    lyricController.removeListener(_onLyricLineChanged);
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    for (final subscription in _lyricSubscriptions) {
      subscription.cancel();
    }
    _seekEvents.close();
    super.dispose();
  }
}
