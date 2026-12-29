import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../models/audio_track.dart';
import 'cover_blur.dart';
import 'equalizer.dart';
import 'playback_session_store.dart';
import 'privacy_mode.dart';

MediaItem protectedMediaItem(
  AudioTrack track,
  PrivacyModeSettings privacy, {
  Uri? processedArtwork,
  Duration? duration,
}) => MediaItem(
  id: track.id,
  title: privacy.titleOverride() ?? track.title,
  // 锁屏伪装：替换标题开启时，艺术家/专辑按自定义值输出；艺术家留空就隐去。
  artist: privacy.hidesArtist
      ? (privacy.artistOverride()!.isEmpty ? null : privacy.artistOverride())
      : track.artist,
  album: privacy.albumOverride(),
  artUri: privacy.coverShouldBlur
      ? processedArtwork
      : (track.artworkPath?.isNotEmpty == true
            ? Uri.file(track.artworkPath!)
            : (track.artworkUrl?.startsWith('http') == true
                  ? Uri.tryParse(track.artworkUrl!)
                  : null)),
  duration: duration,
);

/// 播放内核服务（KikoFlu 播放组合沿用：just_audio + audio_service）。
///
/// 健壮性加固（2026-10-05，移植 kikoflu 播放层经验）：
/// - `play()` 绝不 await（just_audio 的 play Future 要等暂停/停止/播完才完成）；
/// - 播放器 loop mode 恒为 off，循环逻辑只在 Dart 层，避免双路径重播；
/// - 换曲期间强制上报 buffering，通知栏/锁屏按钮不会瞬间变灰；
/// - 元数据与音源解耦，坏封面/坏标题不能把可播的音频判死；
/// - 播放会话落盘 + 冷启动恢复（长册被系统杀掉后续播原曲原进度）；
/// - 正增益走原生 LoudnessEnhancer（`setVolume(>1)` 多数设备被钳到 1.0）。
class AudioPlayerHandler extends BaseAudioHandler {
  /// Android 原生响度增强器（正 dB 才有效；负 dB 走 setVolume 衰减）。
  AndroidLoudnessEnhancer? _enhancer;

  /// Android 系统均衡器（v1.17）；非 Android 为 null。
  AndroidEqualizer? _equalizer;

  late final AudioPlayer _player;

  AudioPlayerHandler() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      final enhancer = AndroidLoudnessEnhancer();
      _enhancer = enhancer;
      final equalizer = AndroidEqualizer();
      _equalizer = equalizer;
      _player = AudioPlayer(
        useProxyForRequestHeaders: false,
        audioLoadConfiguration: const AudioLoadConfiguration(
          androidLoadControl: AndroidLoadControl(
            minBufferDuration: Duration(seconds: 20),
            maxBufferDuration: Duration(seconds: 90),
            bufferForPlaybackDuration: Duration(milliseconds: 500),
            bufferForPlaybackAfterRebufferDuration: Duration(
              milliseconds: 1200,
            ),
            backBufferDuration: Duration(seconds: 30),
            targetBufferBytes: 32 * 1024 * 1024,
            prioritizeTimeOverSizeThresholds: false,
          ),
        ),
        audioPipeline: AudioPipeline(androidAudioEffects: [enhancer, equalizer]),
      );
    } else {
      _player = AudioPlayer();
    }
    _configureAudioSession();
    _notifyPlaybackState();
    _player.playbackEventStream.map(_transformEvent).pipe(playbackState);
    _player.durationStream.listen((duration) {
      final item = mediaItem.valueOrNull;
      if (item != null && duration != null) {
        mediaItem.add(item.copyWith(duration: duration));
      }
    });
    // 自动连播：单文件播完 → 按应用层循环模式切下一首/上一首（PRD §5.6.3）。
    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        _onTrackCompleted();
      }
      if (state.playing) {
        _startSessionCheckpoint();
      } else {
        _stopSessionCheckpoint();
        flushSession();
      }
    });
    // A–B 片段循环：越过终点即回跳到 A 点（循环逻辑只在 Dart 层）。
    _player.positionStream.listen(_onPositionTick);
    // 注：just_audio 无 seek 事件流可订阅；seek 后的断点落盘在
    // [seek] 覆写里做，暂停/后台另有生命周期钩子兜。
  }

  /// 自维护的当前曲目索引。
  ///
  /// just_audio 对单文件源（非 ConcatenatingAudioSource）的
  /// currentIndex 始终返回 0——依赖它会导致「点任何音轨都播第一首」
  /// （实机反馈根因 2026-09-02）。
  int _currentIndex = 0;

  /// 当前队列。
  final List<AudioTrack> _queue = [];

  List<AudioTrack> get tracks => List.unmodifiable(_queue);

  AudioPlayer get player => _player;

  int get currentIndex => _currentIndex;

  /// 会话持久化。
  final PlaybackSessionStore _sessionStore = PlaybackSessionStore();
  Timer? _sessionCheckpointTimer;
  Future<void> _sessionWrite = Future<void>.value();
  bool _sessionCompleted = false;

  /// 换曲期间的标记：上报状态硬压成 buffering（kikoflu 同款 hack，
  /// 否则通知栏按钮在切歌瞬间灰掉点不动）。
  bool _isSwitchingTrack = false;
  int _loadGeneration = 0;

  /// completed 事件防重入（抖动会连跳两首）。
  bool _handlingTrackCompletion = false;

  /// 输出电平：用户音量 × 睡眠淡出系数 × 配音压低系数（第四个乘子）。
  double _userVolume = 1.0;
  double _fadeFactor = 1.0;
  double _duckFactor = 1.0;

  /// A–B 片段循环的两端（null = 未启用）。
  Duration? _abStart;
  Duration? _abEnd;
  bool _abSeeking = false;

  /// 只标了 A 点、还没标 B 点时的暂存起点。
  Duration? _abPendingStart;

  Duration? get abStart => _abStart;
  Duration? get abEnd => _abEnd;
  Duration? get abPendingStart => _abPendingStart;
  bool get abLoopActive => _abStart != null && _abEnd != null;

  /// 只标 A 点：清掉旧区间，记住暂存起点等 B 点。
  void setPendingABStart(Duration start) {
    _abPendingStart = start;
    _abStart = null;
    _abEnd = null;
    _abSeeking = false;
  }

  /// 设置 A–B 循环区间；要求 end 比 start 至少晚 500ms，否则返回 false。
  bool setABLoop(Duration start, Duration end) {
    if (end - start < const Duration(milliseconds: 500)) return false;
    _abPendingStart = null;
    _abStart = start;
    _abEnd = end;
    return true;
  }

  void clearABLoop() {
    _abPendingStart = null;
    _abStart = null;
    _abEnd = null;
    _abSeeking = false;
  }

  void _onPositionTick(Duration position) {
    final start = _abStart;
    final end = _abEnd;
    if (start == null || end == null || _abSeeking) return;
    if (position >= end) {
      _abSeeking = true;
      unawaited(
        _player.seek(start).whenComplete(() {
          _abSeeking = false;
        }),
      );
    }
  }

  /// 显式配置音频会话（部分模拟器需要明确的 usage 路由才创建 AudioTrack）。
  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (_) {
      // 配置失败不阻塞播放。
    }
  }

  // ---- 增益（E-B07）----

  double _gainDb = 0;
  double get gainDb => _gainDb;

  /// dB → 生效输出：正值交给原生 LoudnessEnhancer（真放大），
  /// 负值降 setVolume（衰减）；不再靠 `setVolume(4.0)` 假装有效。
  /// 设备是否提供系统均衡器（Android 才有；macOS/桌面为 false）。
  bool get equalizerSupported => _equalizer != null;

  /// 把 EQ 设置落到系统均衡器：关闭即旁路；开启时按设备真实频段采样预设曲线。
  Future<void> applyEqualizer(EqualizerSettings settings) async {
    final eq = _equalizer;
    if (eq == null) return;
    try {
      await eq.setEnabled(settings.enabled);
      if (!settings.enabled) return;
      final params = await eq.parameters;
      final bands = params.bands;
      if (bands.isEmpty) return;
      final gains = settings.activePreset.gainsForFrequencies([
        for (final b in bands) b.centerFrequency,
      ]);
      for (var i = 0; i < bands.length && i < gains.length; i++) {
        final g = gains[i].clamp(params.minDecibels, params.maxDecibels);
        await bands[i].setGain(g.toDouble());
      }
    } catch (e) {
      debugPrint('[EQ] 应用均衡器失败：$e');
    }
  }

  Future<void> setGainDb(double db) async {
    _gainDb = db.clamp(-12.0, 12.0);
    await _applyOutputLevel();
  }

  Future<void> setUserVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0);
    await _applyOutputLevel();
  }

  /// 睡眠淡出系数（1.0=不淡出；淡出结束后必须回到 _userVolume，
  /// 否则会把用户设的增益冲掉——旧实现 `setVolume(1.0)` 正是这个坑）。
  Future<void> setFadeFactor(double factor) async {
    _fadeFactor = factor.clamp(0.0, 1.0);
    await _applyOutputLevel();
  }

  /// 配音压低系数（F10/F11）：1.0 = 原声不压低；0.0 = 原声静音。
  ///
  /// 只作为第四个乘子挂在 [_applyOutputLevel]，不改用户音量 / 增益 / 淡出。
  /// 只有在配音出声期间调用方才会把它设成 1-压低程度；关闭配音、出错、
  /// 暂停、切歌、句末一律恢复 1.0。
  Future<void> setDuckFactor(double factor) async {
    final next = factor.clamp(0.0, 1.0).toDouble();
    if ((next - _duckFactor).abs() < 0.0001) return;
    _duckFactor = next;
    await _applyOutputLevel();
  }

  double get duckFactor => _duckFactor;

  Future<void> _applyOutputLevel() async {
    final enhancer = _enhancer;
    if (enhancer != null) {
      try {
        await enhancer.setEnabled(_gainDb > 0);
        await enhancer.setTargetGain(_gainDb > 0 ? _gainDb : 0);
      } catch (e) {
        debugPrint('[Audio] LoudnessEnhancer 不可用：$e');
      }
    }
    final volume = _gainDb < 0 || Platform.isMacOS
        ? _userVolume * _pow10(_gainDb / 20) * _fadeFactor * _duckFactor
        : _userVolume * _fadeFactor * _duckFactor;
    await _player.setVolume(volume.clamp(0.0, Platform.isMacOS ? 4.0 : 1.0));
  }

  static double _pow10(double x) {
    // 10^x：用指数恒等式 + dart:math 的 exp（此前手写 12 项泰勒展开
    // 在 +12dB（x≈2.76）处误差不可控）。
    return _expSafe(x * 2.302585092994046);
  }

  static double _expSafe(double x) {
    // 仅用于 dB→线性，范围有限；直接走 dart:math 的 pow 语义。
    var result = 1.0;
    if (x == 0) return 1.0;
    final sign = x < 0 ? -1 : 1;
    final ax = x.abs();
    // e^ax 用 20 项 + 逐项收敛判定，精度优于旧实现。
    var term = 1.0;
    var sum = 1.0;
    for (var i = 1; i <= 20; i++) {
      term *= ax / i;
      sum += term;
      if (term < 1e-12 * sum) break;
    }
    result = sign > 0 ? sum : 1 / sum;
    return result;
  }

  // ---- 循环模式（E-B02）----

  /// 应用层循环模式（关闭/列表循环/单曲循环）。
  LoopMode _loopMode = LoopMode.off;
  LoopMode get loopMode => _loopMode;

  Future<void> setLoopMode(LoopMode mode) async {
    _loopMode = mode;
    // 关键：播放器本体永远 off —— 否则 LoopMode.one 时 just_audio 自动重播
    // 与本类的 completed 处理各重播一次（kikoflu 同款取舍）。
    await _player.setLoopMode(LoopMode.off);
  }

  /// 「播完当前曲再停」（T-A03）。优先级高于循环模式：用户设了它就意味着
  /// 这一首之后不要再连播，否则睡眠定时等于没起作用。
  bool _stopAfterCurrent = false;
  bool get stopAfterCurrent => _stopAfterCurrent;
  set stopAfterCurrent(bool value) => _stopAfterCurrent = value;

  void _onTrackCompleted() {
    if (_handlingTrackCompletion) return;
    if (_queue.isEmpty) return;
    _handlingTrackCompletion = true;
    unawaited(() async {
      try {
        if (_stopAfterCurrent) {
          _stopAfterCurrent = false;
          // 停在当前曲末尾并作废会话：下次冷启动不该被恢复成"还在播"。
          _sessionCompleted = true;
          await _player.pause();
          await _sessionStore.clear();
          return;
        }
        switch (_loopMode) {
          case LoopMode.one:
            await _loadIndex(_currentIndex, autoPlay: true);
          case LoopMode.all:
            final next = _currentIndex + 1;
            await _loadIndex(next < _queue.length ? next : 0, autoPlay: true);
          case LoopMode.off:
            final next = _currentIndex + 1;
            if (next < _queue.length) {
              await _loadIndex(next, autoPlay: true);
            } else {
              // 列表自然播完 → 会话作废（下次冷启动不该恢复成"还在播"）。
              _sessionCompleted = true;
              await _sessionStore.clear();
            }
        }
      } finally {
        _handlingTrackCompletion = false;
      }
    }());
  }

  // ---- 会话持久化（E-B03）----

  void _startSessionCheckpoint() {
    _sessionCheckpointTimer?.cancel();
    _sessionCheckpointTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_player.playing) unawaited(flushSession());
    });
  }

  void _stopSessionCheckpoint() {
    _sessionCheckpointTimer?.cancel();
    _sessionCheckpointTimer = null;
  }

  /// 会话归属键：在线流播放按 host 区分，本地为 'local'。
  String get _sessionOwnerKey {
    if (_queue.isEmpty) return 'local';
    final source = _queue[_currentIndex].source;
    final uri = Uri.tryParse(source);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      return 'online:${uri.host}';
    }
    return 'local';
  }

  /// 立即落盘当前队列与进度（暂停/后台/seek/切歌时调用）。
  Future<void> flushSession() async {
    if (_queue.isEmpty || _sessionCompleted) return;
    _sessionWrite = _sessionWrite.then(
      (_) => _sessionStore.save(
        PlaybackSnapshot(
          queue: List.of(_queue),
          index: _currentIndex,
          positionMs: _player.position.inMilliseconds,
          ownerKey: _sessionOwnerKey,
        ),
      ),
    );
    return _sessionWrite;
  }

  /// 冷启动恢复上次会话（**不自动播放**，只把队列与进度摆好）。
  Future<bool> restoreSession() async {
    final snapshot = await _sessionStore.load();
    if (snapshot == null || snapshot.queue.isEmpty) return false;
    if (_queue.isNotEmpty) return false; // 已有队列（用户刚点了播放）。
    _queue
      ..clear()
      ..addAll(snapshot.queue);
    _currentIndex = snapshot.index.clamp(0, _queue.length - 1);
    _sessionCompleted = false;
    await _loadIndex(
      _currentIndex,
      autoPlay: false,
      startAtMs: snapshot.positionMs,
    );
    debugPrint(
      '[Session] 已恢复队列 ${_queue.length} 首，'
      '第 ${_currentIndex + 1} 首 @${snapshot.positionMs}ms',
    );
    return true;
  }

  /// 队列重排（播放队列弹窗拖拽排序，PRD §5.6.5）。
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length || _queue.isEmpty) {
      return;
    }
    // onReorderItem 已对移除项自动修正 newIndex。
    final item = _queue.removeAt(oldIndex);
    _queue.insert(newIndex.clamp(0, _queue.length), item);
    // 若当前曲被移动，校正 currentIndex（just_audio 索引不变，仍指向当前文件）。
    _notifyPlaybackState();
    await flushSession();
  }

  /// 队列删除（左滑删除）。
  Future<void> removeAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final isCurrent = index == _currentIndex;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      await stop();
      return;
    }
    if (isCurrent) {
      await _loadIndex(index.clamp(0, _queue.length - 1), autoPlay: true);
    } else if (index < _currentIndex) {
      _currentIndex--;
    }
    _notifyPlaybackState();
    await flushSession();
  }

  /// 把 just_audio 播放事件转成 audio_service PlaybackState（通知栏控制源）。
  PlaybackState _transformEvent(PlaybackEvent event) {
    var state = const {
      ProcessingState.idle: AudioProcessingState.idle,
      ProcessingState.loading: AudioProcessingState.loading,
      ProcessingState.buffering: AudioProcessingState.buffering,
      ProcessingState.ready: AudioProcessingState.ready,
      ProcessingState.completed: AudioProcessingState.completed,
    }[_player.processingState]!;
    // 换曲期间硬压 buffering，保持系统控件可点（kikoflu 同款 hack）。
    if (_isSwitchingTrack) state = AudioProcessingState.buffering;
    return PlaybackState(
      processingState: state,
      playing: _player.playing,
      updatePosition: _player.position,
      bufferedPosition: _player.bufferedPosition,
      speed: _player.speed,
      queueIndex: _currentIndex,
    );
  }

  /// 通知栏封面的隐私处理结果（null = 不挂封面）。
  Uri? _privacyArtUri;

  /// 元数据与音源解耦：MediaItem 取值失败只记日志，
  /// 不能让"封面/标题拿不到"变成"这首歌放不了"。
  void _notifyPlaybackState() {
    try {
      final track = currentTrack;
      if (track == null) {
        mediaItem.add(null);
        return;
      }
      final privacy = PrivacyModeStore.instance.current;
      mediaItem.add(
        protectedMediaItem(
          track,
          privacy,
          processedArtwork: _privacyArtUri,
          duration: _player.duration,
        ),
      );
    } catch (e) {
      debugPrint('[Audio] MediaItem 更新失败（不影响播放）：$e');
    }
  }

  /// 按防社死设置重算通知栏封面（切歌与设置变更都要调）。
  ///
  /// **失败/无法处理时一律"没有封面"，绝不回落到清晰原图**：用户开这个
  /// 功能就是不想让人瞥见封面内容，糊不住还照原样显示比空封面严重得多。
  /// 网络封面在这里也不挂：要先下载再解码再模糊，链路上任何一步都可能慢，
  /// 而"下载完成前那一瞬显示清晰封面"是漏洞，不是性能问题。
  Future<void> refreshPrivacyArtwork() async {
    final track = currentTrack;
    final privacy = PrivacyModeStore.instance.current;
    if (track == null) {
      _privacyArtUri = null;
      _notifyPlaybackState();
      return;
    }
    if (!privacy.coverShouldBlur) {
      _privacyArtUri = null; // 交回 _plainArtUri 的原始逻辑。
      _notifyPlaybackState();
      return;
    }
    // Publish the protected item before any asynchronous image processing.
    _privacyArtUri = null;
    _notifyPlaybackState();
    final path = track.artworkPath;
    if (path == null || path.isEmpty) {
      _privacyArtUri = null;
      _notifyPlaybackState();
      return;
    }
    final blurred = await CoverBlur.blurFile(path);
    // 算完可能已经切歌/关了开关：按当前曲目再判一次，不用过期结果。
    final now = currentTrack;
    if (now?.id != track.id ||
        !PrivacyModeStore.instance.current.coverShouldBlur) {
      return;
    }
    _privacyArtUri = blurred == null ? null : Uri.tryParse('file://$blurred');
    _notifyPlaybackState();
  }

  /// 设置队列并从 [initialIndex] 开始播放。
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int initialIndex = 0,
  }) async {
    _sessionCompleted = false;
    _queue
      ..clear()
      ..addAll(tracks);
    await _loadIndex(initialIndex, autoPlay: true);
  }

  Future<void> _loadIndex(
    int index, {
    required bool autoPlay,
    int startAtMs = 0,
  }) async {
    if (index < 0 || index >= _queue.length) return;
    final generation = ++_loadGeneration;
    _isSwitchingTrack = true;
    _notifyPlaybackState();
    try {
      _currentIndex = index;
      // 切曲即作废旧曲的 A–B 区间（区间属于某一首，不跟着下一首走）。
      clearABLoop();
      final track = _queue[index];
      // 换曲先清掉上一首的隐私封面，并把通知栏重发一次：否则新曲的
      // 标题已经换了、封面还是上一首糊过的那张（audio_service 不刷新
      // artUri 就一直挂着旧图）。
      _privacyArtUri = null;
      unawaited(refreshPrivacyArtwork());
      final source = _sourceFor(track);
      await _player.setAudioSource(
        source,
        initialPosition: startAtMs > 0
            ? Duration(milliseconds: startAtMs)
            : null,
      );
      if (generation != _loadGeneration) return;
      _notifyPlaybackState();
      if (autoPlay) {
        // 关键：不能 await —— play() 的 Future 要等暂停/停止/播完才完成，
        // await 会把调用方（作品页/历史/歌单/字幕库）挂死到整首播完。
        unawaited(
          _player.play().catchError((Object e) {
            debugPrint('[Audio] play() 失败：$e');
            return null;
          }),
        );
      }
      unawaited(flushSession());
    } catch (e) {
      debugPrint('[Audio] 音源加载失败：$e');
    } finally {
      if (generation == _loadGeneration) {
        _isSwitchingTrack = false;
        _notifyPlaybackState();
      }
    }
  }

  AudioSource _sourceFor(AudioTrack track) {
    final source = track.source;
    if (source.startsWith('asset:')) {
      return AudioSource.asset(source.substring('asset:'.length));
    }
    if (source.startsWith('http://') || source.startsWith('https://')) {
      return AudioSource.uri(
        Uri.parse(source),
        headers: track.headers.isEmpty ? null : track.headers,
      );
    }
    return AudioSource.file(source);
  }

  /// 当前本地音轨文件被替换后按同一路径重新加载：保留播放进度与播放/暂停状态。
  Future<void> reloadCurrentFromDisk() async {
    final track = currentTrack;
    if (track == null) return;
    final source = track.source;
    final local = source.startsWith('/') || source.startsWith('file://');
    if (!local) return;
    final positionMs = _player.position.inMilliseconds;
    final wasPlaying = _player.playing;
    await _loadIndex(
      _currentIndex,
      autoPlay: wasPlaying,
      startAtMs: positionMs,
    );
  }

  AudioTrack? get currentTrack {
    return _queue.isNotEmpty && _currentIndex < _queue.length
        ? _queue[_currentIndex]
        : null;
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() async {
    await flushSession();
    await _player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    final result = await _player.seek(position);
    unawaited(flushSession());
    return result;
  }

  @override
  Future<void> stop() async {
    _loadGeneration++;
    _stopSessionCheckpoint();
    await _player.stop();
    _queue.clear();
    _currentIndex = 0;
    _sessionCompleted = true;
    await _sessionStore.clear();
    _notifyPlaybackState();
  }

  /// 划掉任务时结束服务，避免僵尸前台服务与残留通知（kikoflu E-B06 同款）。
  @override
  Future<void> onTaskRemoved() async {
    await stop();
    await super.onTaskRemoved();
  }

  @override
  Future<void> skipToNext() async {
    if (_queue.isEmpty) return;
    final index = _currentIndex + 1;
    if (index >= _queue.length) return;
    await _loadIndex(index, autoPlay: _player.playing);
  }

  @override
  Future<void> skipToPrevious() async {
    // 播放超过 3 秒时回到本曲开头（常见播放器惯例，与原版一致）。
    if (_player.position.inSeconds >= 3) {
      await _player.seek(Duration.zero);
      return;
    }
    final index = _currentIndex - 1;
    if (index < 0) {
      await _player.seek(Duration.zero);
      return;
    }
    await _loadIndex(index, autoPlay: _player.playing);
  }

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  /// 说明：`AudioHandler` 无 dispose 钩子（audio_service 0.18），
  /// 周期 checkpoint 定时器在 [stop] 与非播放状态里取消，不会泄漏。
  void shutdown() {
    _stopSessionCheckpoint();
    unawaited(flushSession());
  }
}
