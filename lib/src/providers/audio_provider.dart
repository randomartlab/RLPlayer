import '../services/network_transport.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:permission_handler/permission_handler.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer, LoopMode, PlayerState;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';

import '../services/privacy_mode.dart';
import '../services/tts_service.dart';
import '../services/tts_settings.dart';
import '../services/equalizer.dart';
import '../services/screen_awake_service.dart';
import '../services/audio_motion_controller.dart';
import '../services/floating_lyric_service.dart';
import '../widgets/player/lyric_view.dart';

import '../models/audio_track.dart';
import '../services/listening_stats.dart';
import '../models/subtitle_entry.dart';
import '../services/audio_player_service.dart';
import '../services/file_change_guard.dart';
import '../services/playback_subtitles.dart';
import '../services/subtitle_resolver.dart';
import '../services/work_identity.dart';
import 'subtitle_library_provider.dart';

/// 播放状态提供者（provider/ChangeNotifier 版，对齐 KikoFlu audio_provider 职责）。
///
/// M1 范围：当前音轨、播放/暂停、进度流、seek、上一曲/下一曲、迷你播放条可见性。
class AudioPlayerProvider extends ChangeNotifier with WidgetsBindingObserver {
  final AudioPlayerHandler handler;
  SubtitleLibraryProvider? _subtitleLibrary;
  int _subtitleGeneration = 0;
  String? _subtitleRequestKey;
  String? _subtitleSignature;
  ResolvedSubtitle subtitleSource = const ResolvedSubtitle(
    origin: SubtitleOrigin.none,
  );
  bool subtitleLoading = false;
  String? subtitleError;
  bool _disposed = false;

  void attachSubtitleLibrary(SubtitleLibraryProvider library) {
    if (identical(library, _subtitleLibrary)) return;
    _subtitleLibrary?.removeListener(_onSubtitleLibraryChanged);
    _subtitleLibrary = library;
    library.addListener(_onSubtitleLibraryChanged);
    _syncSubtitles();
  }

  void _onSubtitleLibraryChanged() => _syncSubtitles();
  void _syncSubtitles() {
    final track = _currentTrack;
    final key = track == null
        ? null
        : '${track.id}|${track.source}|${track.matchingName}|${track.relativePath}|${track.lyricPath}|${track.subtitlePath}|${track.subtitleUrl}|${track.subtitleCandidates.map((e) => '${e.url}:${e.name}:${e.headers}').join(';')}|${_manualSubtitles[track.id]}|${_subtitleLibrary?.revision}|${_subtitleLibrary?.libraryFirst}|${_subtitleLibrary?.loading}';
    if (key == _subtitleRequestKey) return;
    final trackChanged = _subtitleRequestKey?.split('|').first != track?.id;
    _subtitleRequestKey = key;
    final generation = ++_subtitleGeneration;
    if (trackChanged) {
      lyricController.lyrics = null;
      _subtitleSignature = null;
      subtitleSource = const ResolvedSubtitle(origin: SubtitleOrigin.none);
    }
    if (track == null) {
      subtitleLoading = false;
      subtitleError = null;
      return;
    }
    subtitleLoading = true;
    subtitleError = null;
    unawaited(_loadSubtitles(track, generation));
  }

  void retrySubtitleMatch() {
    _subtitleRequestKey = '${_currentTrack?.id}|retry';
    _syncSubtitles();
    notifyListeners();
  }

  Future<void> _loadSubtitles(AudioTrack track, int generation) async {
    try {
      final library = _subtitleLibrary;
      List<SubtitleEntry> entries = const [];
      try {
        entries = library == null
            ? const []
            : await library.candidates(track.rjCode, track.matchingName);
      } catch (e) {
        debugPrint('[Subtitle] 索引暂不可用，继续尝试音轨字幕：$e');
      }
      var manualPath = _manualSubtitles[track.id];
      if (manualPath == null && library != null) {
        try {
          manualPath = await library.trackLinkFor(track.id);
        } catch (e) {
          debugPrint('[Subtitle] 手动关联读取失败：$e');
        }
        if (_disposed || generation != _subtitleGeneration) return;
      }
      final loaded = await loadPlaybackSubtitle(
        track,
        entries: entries,
        manualPath: manualPath,
        libraryFirst: library?.libraryFirst ?? true,
        audioRelativePaths: handler.tracks
            .where(
              (t) =>
                  canonicalWorkKey(t.rjCode) == canonicalWorkKey(track.rjCode),
            )
            .map((t) => t.relativePath ?? t.matchingName),
      );
      if (_disposed || generation != _subtitleGeneration) return;
      if (loaded.source.path != subtitleSource.path ||
          loaded.source.url != subtitleSource.url ||
          loaded.signature != _subtitleSignature ||
          !lyricController.hasLyrics) {
        lyricController.lyrics = loaded.lyrics;
      }
      _subtitleSignature = loaded.signature;
      subtitleSource = loaded.source;
      subtitleError = null;
      lyricController.locateTo(handler.player.position);
      unawaited(_restoreSubtitleOffset(track.id, _subtitleKeyOf(loaded.source)));
      debugPrint(
        '[Subtitle] ${track.title} ← ${subtitleSource.origin.name} ${subtitleSource.displayName ?? '无'}',
      );
    } catch (e) {
      if (generation == _subtitleGeneration) subtitleError = '$e';
    }
    if (!_disposed && generation == _subtitleGeneration) {
      subtitleLoading = false;
      notifyListeners();
    }
  }

  AudioPlayerProvider(this.handler) {
    _currentTrack = handler.currentTrack;
    _isPlaying = handler.player.playing;
    AudioMotionController.instance.bind(handler.player);

    // 悬浮桌面歌词（M5）：全局歌词状态 + 位置订阅（播放器关闭后仍联动）。
    _lyricSubscriptions.addAll([
      positionStream.listen(lyricController.locateTo),
      seekEvents.listen(lyricController.locateTo),
      positionStream.listen(_trackListeningStats),
    ]);
    lyricController.addListener(_onLyricLineChanged);

    _subscriptions.addAll([
      handler.player.playerStateStream.listen((state) {
        _currentTrack = handler.currentTrack;
        _isPlaying = state.playing;
        if (!state.playing) unawaited(stopTts());
        _syncScreenAwake();
        _syncSubtitles();
        _ensureDiskWatch();
        notifyListeners();
      }),
      handler.player.currentIndexStream.listen((_) {
        _currentTrack = handler.currentTrack;
        _syncScreenAwake();
        _syncSubtitles();
        _ensureDiskWatch();
        notifyListeners();
      }),
    ]);

    // 防社死开关一改，通知栏的标题/艺术家/封面就得立刻重发：
    // 只在切歌时刷新的话，用户拉下通知栏看到的还是旧的那一套，
    // 而这正是他关掉功能后最想马上确认的地方。
    PrivacyModeStore.instance.addListener(_onPrivacyChanged);
    _privacyUnlisten = () =>
        PrivacyModeStore.instance.removeListener(_onPrivacyChanged);

    // 中文配音：设置页改的压低程度/后端地址要立刻生效。
    TtsService.instance.applySettings(TtsSettingsStore.instance.current);
    TtsSettingsStore.instance.addListener(_onTtsSettingsChanged);
    _ttsSettingsUnlisten =
        () => TtsSettingsStore.instance.removeListener(_onTtsSettingsChanged);
    unawaited(TtsSettingsStore.instance.ready.then((_) {
      if (_disposed) return;
      TtsService.instance.applySettings(TtsSettingsStore.instance.current);
      if (_ttsSpeaking) {
        handler.setDuckFactor(TtsSettingsStore.instance.current.duckFactor);
      }
    }));

    // 均衡器（v1.17）：Android 落到系统 Equalizer；桌面端只保存设置。
    unawaited(_applyEqualizer());
    EqualizerStore.instance.addListener(_onEqualizerChanged);
    _equalizerUnlisten =
        () => EqualizerStore.instance.removeListener(_onEqualizerChanged);
    unawaited(EqualizerStore.instance.ready.then((_) {
      if (!_disposed) unawaited(_applyEqualizer());
    }));

    // 生命周期：切后台/被挂起立即落断点（否则系统杀掉丢最后几分钟进度）。
    WidgetsBinding.instance.addObserver(this);
    // 冷启动恢复上次播放会话（只摆好队列与进度，不自动开播）。
    unawaited(
      handler.restoreSession().then((restored) async {
        if (restored) {
          _currentTrack = handler.currentTrack;
          _syncSubtitles();
          unawaited(_maybeArmResumePrompt());
          notifyListeners();
        }
      }),
    );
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
        unawaited(configureSystemNetwork());
        _syncScreenAwake();
        unawaited(_checkCurrentFileChanged());
        if (subtitleSource.isNone) retrySubtitleMatch();
    }
  }

  // ---- 当前本地音轨的文件变更监视（同路径替换混音后自动重载）----

  Timer? _diskWatchTimer;
  String? _diskWatchPath;
  int? _diskWatchSize;
  int? _diskWatchMtimeMs;
  String? _diskWatchHash;
  int _diskWatchLastSampleMs = 0;

  static const int _diskWatchSampleEveryMs = 30 * 1000;

  static String? _localPathOf(String source) {
    if (source.startsWith('file://')) {
      try {
        return Uri.parse(source).toFilePath();
      } catch (_) {
        return null;
      }
    }
    return source.startsWith('/') ? source : null;
  }

  void _ensureDiskWatch() {
    if (_disposed) return;
    _diskWatchTimer ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_checkCurrentFileChanged()),
    );
    unawaited(_rememberCurrentFile());
  }

  void _clearDiskWatch() {
    _diskWatchPath = null;
    _diskWatchSize = null;
    _diskWatchMtimeMs = null;
    _diskWatchHash = null;
    _diskWatchLastSampleMs = 0;
  }

  Future<void> _rememberCurrentFile() async {
    final track = _currentTrack;
    final path = track == null ? null : _localPathOf(track.source);
    if (path == null) {
      _clearDiskWatch();
      return;
    }
    try {
      final stat = await File(path).stat();
      final hash = await FileChangeGuard.sampleHash(File(path), stat.size);
      // 异步期间切了歌就作废，别把上一首的指纹记到这一首头上。
      final nowPath = _currentTrack == null
          ? null
          : _localPathOf(_currentTrack!.source);
      if (nowPath != path) return;
      _diskWatchPath = path;
      _diskWatchSize = stat.size;
      _diskWatchMtimeMs = stat.modified.millisecondsSinceEpoch;
      _diskWatchHash = hash;
      _diskWatchLastSampleMs = DateTime.now().millisecondsSinceEpoch;
    } on FileSystemException {
      _clearDiskWatch();
    }
  }

  Future<void> _checkCurrentFileChanged() async {
    if (_disposed) return;
    final track = _currentTrack;
    final path = track == null ? null : _localPathOf(track.source);
    if (path == null || path != _diskWatchPath) {
      await _rememberCurrentFile();
      return;
    }
    try {
      final stat = await File(path).stat();
      if (stat.type == FileSystemEntityType.notFound) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      var changed = stat.size != _diskWatchSize ||
          stat.modified.millisecondsSinceEpoch != _diskWatchMtimeMs;
      if (!changed) {
        // 大小与时间戳都没变：近期文件或到抽样间隔时补算哈希，抓“原样回写
        // 时间戳”的替换。
        final recent =
            _diskWatchMtimeMs != null &&
            FileChangeGuard.withinRecentWindow(_diskWatchMtimeMs!);
        if (recent || now - _diskWatchLastSampleMs >= _diskWatchSampleEveryMs) {
          _diskWatchLastSampleMs = now;
          final hash = await FileChangeGuard.sampleHash(File(path), stat.size);
          if (_diskWatchHash != null && _diskWatchHash!.isNotEmpty &&
              hash != _diskWatchHash) {
            changed = true;
          } else {
            _diskWatchHash = hash;
          }
        }
      }
      if (!changed) return;
      // 写入抖动：等 300ms 再看一次，两次一致才重载，避免把半截文件交给解码器。
      final stable = await FileChangeGuard.stableStat(File(path));
      if (stable == null) return;
      final newHash = await FileChangeGuard.sampleHash(File(path), stable.size);
      final nowPath = _currentTrack == null
          ? null
          : _localPathOf(_currentTrack!.source);
      if (nowPath != path) return;
      // 先记下新指纹，避免重载期间又重复触发。
      _diskWatchSize = stable.size;
      _diskWatchMtimeMs = stable.modified.millisecondsSinceEpoch;
      _diskWatchHash = newHash;
      _diskWatchLastSampleMs = DateTime.now().millisecondsSinceEpoch;
      await handler.reloadCurrentFromDisk();
      retrySubtitleMatch();
    } on FileSystemException {
      // 文件正在被写入或已删除：下一轮再看，不做半截重载。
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
    unawaited(
      floatingLyric.pushLyric(_isPlaying ? lyricController.activeText : null),
    );
    _maybeSpeakActiveLine();
  }

  // ===================== 续播询问 v1.16 =====================

  bool _resumePromptPending = false;
  bool get resumePromptPending => _resumePromptPending;

  /// 冷启动恢复会话后：偏好开着且进度 ≥5 秒（且离结尾 >5 秒）才摆出询问。
  Future<void> _maybeArmResumePrompt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ask = prefs.getBool('pref_resume_prompt') ?? true;
      if (!ask || _disposed) return;
      final pos = handler.player.position;
      final total = handler.player.duration;
      if (pos < const Duration(seconds: 5)) return;
      if (total != null && total - pos < const Duration(seconds: 5)) return;
      _resumePromptPosition = pos;
      _resumePromptPending = true;
      notifyListeners();
    } catch (_) {}
  }

  Duration _resumePromptPosition = Duration.zero;
  Duration get resumePromptPosition => _resumePromptPosition;

  /// 用户选择「继续听」：留在恢复的位置。
  void acceptResumePrompt() {
    if (!_resumePromptPending) return;
    _resumePromptPending = false;
    notifyListeners();
  }

  /// 用户选择「从头播放」：回 0 并关掉询问（是否开播由用户点播放）。
  Future<void> restartFromBeginning() async {
    _resumePromptPending = false;
    await seek(Duration.zero);
    if (!_disposed) notifyListeners();
  }

  // ===================== 中文配音（TTS）v1.16 =====================

  /// 播放页的配音开关（会话级，不持久化）。
  bool _ttsEnabled = false;
  bool get ttsEnabled => _ttsEnabled;

  /// 当前是否正在出声（duck 正在生效）。
  bool _ttsSpeaking = false;
  bool get ttsSpeaking => _ttsSpeaking;

  /// 最近一次配音失败/停止的原因（UI 提示并自动恢复原声）。
  String? _ttsNotice;
  String? get ttsNotice => _ttsNotice;

  /// 每次切句/关开关/暂停递增；合成回来发现 token 变了就直接丢弃，避免旧句盖新句。
  int _ttsToken = 0;
  int _ttsSpokenIndex = -1;
  int _ttsSpokenTrack = -1;
  AudioPlayer? _ttsAudio;
  VoidCallback? _ttsSettingsUnlisten;

  VoidCallback? _equalizerUnlisten;

  void _onEqualizerChanged() => unawaited(_applyEqualizer());

  Future<void> _applyEqualizer() =>
      handler.applyEqualizer(EqualizerStore.instance.current);

  /// 设备是否支持系统均衡器（Android 才有）。
  bool get equalizerSupported => handler.equalizerSupported;

  void _onTtsSettingsChanged() {
    if (_disposed) return;
    final settings = TtsSettingsStore.instance.current;
    TtsService.instance.applySettings(settings);
    if (_ttsSpeaking) handler.setDuckFactor(settings.duckFactor);
    notifyListeners();
  }

  /// 一句该念什么：优先用该行译文（译文表按原文 trim 索引），没有译文回落原文。
  String ttsTextForLine(String original) {
    final map = lyricController.translationMap;
    if (map != null && map.isNotEmpty) {
      final translated = map[original] ?? map[original.trim()];
      if (translated != null && translated.trim().isNotEmpty) {
        return translated.trim();
      }
    }
    return original.trim();
  }

  void _maybeSpeakActiveLine() {
    if (!_ttsEnabled || !_isPlaying) return;
    if (!lyricController.hasLyrics) return;
    final index = lyricController.activeIndex;
    if (index < 0) return;
    final trackIdentity = _currentTrack?.id.hashCode ?? 0;
    if (index == _ttsSpokenIndex && trackIdentity == _ttsSpokenTrack) return;
    final lines = lyricController.lyrics?.lines;
    if (lines == null || index >= lines.length) return;
    final text = ttsTextForLine(lines[index].text);
    _ttsSpokenIndex = index;
    _ttsSpokenTrack = trackIdentity;
    if (text.isEmpty) return; // 空行/纯音乐标记跳过，但占位避免反复触发。
    unawaited(_speak(text));
  }

  Future<void> _speak(String text) async {
    final token = ++_ttsToken;
    _ttsNotice = null;
    try {
      final bytes = await TtsService.instance.synthesize(text);
      if (_disposed || token != _ttsToken || !_ttsEnabled || !_isPlaying) {
        return;
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/rlplayer_tts_line.wav');
      await file.writeAsBytes(bytes, flush: true);
      if (_disposed || token != _ttsToken || !_ttsEnabled || !_isPlaying) {
        return;
      }
      final audio = _ttsAudio ??= AudioPlayer();
      await audio.stop();
      if (token != _ttsToken) return;
      await audio.setFilePath(file.path);
      if (token != _ttsToken) return;
      _ttsSpeaking = true;
      // 第四个乘子：只在配音真正出声时压低原声；合成本身的等待时间不压低。
      handler.setDuckFactor(TtsSettingsStore.instance.current.duckFactor);
      if (!_disposed) notifyListeners();
      await audio.play();
      if (token == _ttsToken) {
        _ttsSpeaking = false;
        handler.setDuckFactor(1.0);
        if (!_disposed) notifyListeners();
      }
    } catch (e) {
      if (token == _ttsToken && !_disposed) {
        _ttsSpeaking = false;
        handler.setDuckFactor(1.0); // 失败立刻恢复原声。
        _ttsNotice = '配音失败，已恢复原声：$e';
        notifyListeners();
      }
    }
  }

  /// 播放页开关。
  Future<void> setTtsEnabled(bool enabled) async {
    if (_ttsEnabled == enabled) return;
    _ttsEnabled = enabled;
    _ttsNotice = null;
    if (!enabled) {
      await stopTts();
    } else {
      _ttsSpokenIndex = -1;
      TtsService.instance.applySettings(TtsSettingsStore.instance.current);
      notifyListeners();
      if (_isPlaying) {
        unawaited(TtsService.instance.probe());
        _maybeSpeakActiveLine();
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> toggleTts() => setTtsEnabled(!_ttsEnabled);

  /// 立即停止配音并恢复原声（暂停、切歌、关闭开关都走这里）。
  Future<void> stopTts() async {
    _ttsToken++;
    final wasSpeaking = _ttsSpeaking;
    _ttsSpeaking = false;
    _ttsSpokenIndex = -1;
    handler.setDuckFactor(1.0);
    try {
      await _ttsAudio?.stop();
    } catch (_) {}
    if (wasSpeaking && !_disposed) notifyListeners();
  }

  // ===================== A–B 片段循环 v1.16 =====================

  Duration? get abLoopStart => handler.abStart;
  Duration? get abLoopEnd => handler.abEnd;
  Duration? get abLoopPendingStart => handler.abPendingStart;
  bool get abLoopActive => handler.abLoopActive;

  /// 设 A 点（当前播放位置）；已有 B 点时若 A≥B 则清掉旧 B。
  void markABStart() {
    final pos = handler.player.position;
    final end = handler.abEnd;
    if (end != null && end - pos < const Duration(milliseconds: 500)) {
      handler.setABLoop(pos, end + const Duration(milliseconds: 600));
    } else if (end != null) {
      handler.setABLoop(pos, end);
    } else {
      handler.setPendingABStart(pos);
    }
    notifyListeners();
  }

  void markABEnd() {
    final start = handler.abStart;
    final pos = handler.player.position;
    if (start == null) return;
    if (pos - start < const Duration(milliseconds: 500)) {
      return;
    }
    handler.setABLoop(start, pos);
    notifyListeners();
  }

  void clearABLoop() {
    handler.clearABLoop();
    notifyListeners();
  }

  AudioTrack? _currentTrack;
  bool _isPlaying = false;

  Duration? _lastStatsPos;
  String? _lastStatsTrackId;

  /// 听音计时：只在播放中累计相邻位置事件的正增量，单次钳到 2 秒内，
  /// seek / 换曲产生的跳变不计入。
  void _trackListeningStats(Duration pos) {
    final track = _currentTrack;
    final last = _lastStatsPos;
    final sameTrack = track != null && track.id == _lastStatsTrackId;
    _lastStatsPos = pos;
    _lastStatsTrackId = track?.id;
    if (track == null || !_isPlaying || !sameTrack || last == null) return;
    final delta = pos - last;
    if (delta <= Duration.zero || delta > const Duration(seconds: 2)) return;
    ListeningStatsStore.instance.recordNow(track.id, delta.inMilliseconds);
  }

  AudioTrack? get currentTrack => _currentTrack;

  /// 手动指定的字幕/歌词覆盖（T-B07：从字幕库或文件树"加载为字幕"）。
  ///
  /// 内存里按音轨 id 记一份即时生效；v1.13.1 起同时写入独立的
  /// `subtitle_track_links` 表（音轨级手动关联），不改扫描结果里的
  /// lyricPath/subtitlePath，重扫不会覆盖用户选择，重启后仍生效。
  final Map<String, String> _manualSubtitles = {};

  String _subtitleKeyOf(ResolvedSubtitle source) =>
      (source.path ?? source.url ?? '').toString();

  /// 读取并应用「本音轨 + 本字幕」上次保存的调轴；换成另一份字幕时轴归零。
  Future<void> _restoreSubtitleOffset(String trackId, String key) async {
    final library = _subtitleLibrary;
    var ms = 0;
    if (library != null && key.isNotEmpty) {
      try {
        ms = await library.offsetFor(trackId, key);
      } catch (e) {
        debugPrint('[Subtitle] 调轴读取失败：$e');
      }
    }
    if (_disposed || currentTrack?.id != trackId) return;
    if (_subtitleKeyOf(subtitleSource) != key) return;
    lyricController.setOffset(Duration(milliseconds: ms));
  }

  /// 保存当前音轨、当前字幕的调轴（按音轨 id + 字幕路径/URL 分开存）。
  Future<void> persistSubtitleOffset(int offsetMs) async {
    final track = currentTrack;
    final library = _subtitleLibrary;
    if (track == null || library == null) return;
    final key = _subtitleKeyOf(subtitleSource);
    if (key.isEmpty) return;
    try {
      await library.saveOffsetFor(track.id, key, offsetMs);
    } catch (e) {
      debugPrint('[Subtitle] 调轴保存失败：$e');
    }
  }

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
    final track = currentTrack;
    final library = _subtitleLibrary;
    if (track != null && track.id == trackId && library != null) {
      if (path == null || path.isEmpty) {
        unawaited(library.clearTrackLink(trackId).catchError((Object e) {
          debugPrint('[Subtitle] 手动关联清除失败：$e');
        }));
      } else {
        unawaited(
          library
              .saveTrackLink(
                trackKey: trackId,
                workKey: track.rjCode,
                audioName: track.matchingName,
                relativePath: track.relativePath,
                subtitlePath: path,
              )
              .catchError((Object e) {
                debugPrint('[Subtitle] 手动关联保存失败：$e');
              }),
        );
      }
    }
    _syncSubtitles();
    notifyListeners();
  }

  /// 当前音轨时长（同步读，历史记录用）。
  Duration? get duration => handler.player.duration;

  bool get isPlaying => _isPlaying;

  /// 进度流：createPositionStream 本地时钟外推。
  ///
  /// 默认 positionStream 依赖平台位置事件——MuMu 等模拟器上事件不回调导致
  /// 进度/歌词冻结（音频实际在播）。此流按 playWhenReady+speed 本地推算，
  /// 平台事件缺失时依然平滑推进。
  Stream<Duration> get positionStream => handler.player.createPositionStream(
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
  bool _notificationRequested = false;
  Future<void> _requestPlaybackNotification() async {
    if (_notificationRequested ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android)
      return;
    _notificationRequested = true;
    try {
      await Permission.notification.request();
    } catch (e) {
      debugPrint('[Audio] 通知权限未授予：$e');
    }
  }

  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int initialIndex = 0,
  }) async {
    unawaited(_requestPlaybackNotification());
    notifyListeners();
    await handler.playTracks(tracks, initialIndex: initialIndex);
  }

  Future<void> play() {
    unawaited(_requestPlaybackNotification());
    if (subtitleSource.isNone && !subtitleLoading) retrySubtitleMatch();
    return handler.play();
  }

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
      DateTime.now().year,
      DateTime.now().month,
      DateTime.now().day,
      hour,
      minute,
    );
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
    _sleepDuration =
        (_sleepDuration ?? Duration.zero) + Duration(minutes: minutes);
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

  @override
  void dispose() {
    _disposed = true;
    AudioMotionController.instance.unbind(handler.player);
    _subtitleGeneration++;
    _subtitleLibrary?.removeListener(_onSubtitleLibraryChanged);
    WidgetsBinding.instance.removeObserver(this);
    _privacyUnlisten?.call();
    _ttsSettingsUnlisten?.call();
    _equalizerUnlisten?.call();
    _ttsToken++;
    handler.setDuckFactor(1.0);
    unawaited(_ttsAudio?.dispose());
    _sleepTimer?.cancel();
    _diskWatchTimer?.cancel();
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
