import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer, ProcessingState;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/audio_features.dart';
import 'beat_analyzer.dart';
import 'motion_director.dart';

/// 封面律动控制器：接收 ExoPlayer 解码后 PCM 的特征帧，先过鼓点判定，
/// 再交给 [MotionDirector] 合成画面数值。
///
/// 只在 Android、开关打开、正在播放且画面舞台在监听时向原生开流；暂停、
/// 离开页面或关闭开关立即停流并清空画面。原地替换文件后的重载由播放器
/// 自己的 flush/reset 触发特征帧的 isReset，历史自动清零。
class AudioMotionController extends ChangeNotifier {
  AudioMotionController();

  static final AudioMotionController instance = AudioMotionController();

  static const String _prefEnabled = 'artwork_motion_enabled';
  static const String _legacyPrefEnabled = 'artwork_spectrum_motion';
  static const String _prefPreset = 'artwork_motion_preset';
  static const String _prefSensitivity = 'artwork_motion_sensitivity';
  static const String _prefStrength = 'artwork_motion_strength';
  static const MethodChannel _control =
      MethodChannel('dev.rlplayer/spectrum/control');
  static const EventChannel _features =
      EventChannel('dev.rlplayer/spectrum/features');

  final MotionDirector director = MotionDirector();
  final BeatAnalyzer _analyzer = BeatAnalyzer();

  SharedPreferences? _prefs;
  bool _inited = false;
  bool get inited => _inited;

  bool get supported => !kIsWeb && Platform.isAndroid;

  bool _enabled = false;
  bool get enabled => _enabled;

  String _presetId = 'heart';
  String get presetId => _presetId;
  MotionPreset get preset => motionPresetById(_presetId);

  int _sensitivity = 50;
  int get sensitivity => _sensitivity;

  int _strengthPercent = 100;
  int get strengthPercent => _strengthPercent;
  double get strength => _strengthPercent / 100.0;

  String? _notice;
  String? get notice => _notice;

  /// 仅用于测试的直通模式：不碰平台通道，也不看 supported。
  bool _debugMode = false;

  AudioPlayer? _player;
  final List<StreamSubscription<dynamic>> _playerSubs = [];
  bool _playing = false;

  StreamSubscription<dynamic>? _featureSub;
  bool _engineOn = false;
  bool _starting = false;
  Timer? _stallTimer;
  int _receivedFrames = 0;
  int get receivedFrames => _receivedFrames;
  bool get engineOn => _engineOn;
  bool get analysisReliable => _engineOn && !(_notice?.contains('没有收到') ?? false);

  /// App 启动时恢复偏好；不申请任何权限。旧版频谱开关自动迁移。
  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      final hasStored = prefs.containsKey(_prefEnabled);
      final hasLegacy = prefs.containsKey(_legacyPrefEnabled);
      final legacy = prefs.getBool(_legacyPrefEnabled) ?? false;
      if (!hasStored && hasLegacy) {
        await prefs.setBool(_prefEnabled, legacy);
        await prefs.remove(_legacyPrefEnabled);
      }
      _enabled = hasStored
          ? (prefs.getBool(_prefEnabled) ?? false)
          : (hasLegacy && legacy);
      _presetId = motionPresetById(prefs.getString(_prefPreset)).id;
      _sensitivity = (prefs.getInt(_prefSensitivity) ?? 50).clamp(0, 100);
      _strengthPercent =
          (prefs.getInt(_prefStrength) ?? 100).clamp(30, 130);
      _analyzer.gateDb = gateDbForSensitivity(_sensitivity);
      director.setPreset(_presetId);
      director.strengthScale = strength;
      if (_enabled && !supported) _enabled = false;
    } catch (_) {
      // 偏好读不到就按默认（关、心跳、灵敏度 50、强度 100%）工作。
    }
  }

  void bind(AudioPlayer player) {
    unbind(_player);
    _player = player;
    // 只有真正处于 ready 且 playing 时才开流：暂停、播放完成或正在缓冲时
    // 没有 PCM 可解，若仍算作「在播」，要么白开一条流，要么误报没有数据。
    _playing = player.playing && player.processingState == ProcessingState.ready;
    _playerSubs.add(
      player.playerStateStream.listen((state) {
        final ready = state.processingState == ProcessingState.ready;
        _playing = state.playing && ready;
        unawaited(_syncEngine());
      }),
    );
    unawaited(_syncEngine());
  }

  void unbind(AudioPlayer? player) {
    if (player == null || !identical(_player, player)) return;
    for (final sub in _playerSubs) {
      sub.cancel();
    }
    _playerSubs.clear();
    _player = null;
    _playing = false;
    unawaited(_syncEngine());
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    unawaited(_syncEngine());
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) unawaited(_syncEngine());
  }

  Future<bool> setEnabled(bool value) async {
    if (!value) {
      _enabled = false;
      _notice = null;
      await _persistBool(_prefEnabled, false);
      await _syncEngine();
      notifyListeners();
      return true;
    }
    if (!supported && !_debugMode) {
      _notice = '仅 Android 支持解码律动，当前平台已退回歌词轻颤';
      notifyListeners();
      return false;
    }
    _enabled = true;
    _notice = null;
    await _persistBool(_prefEnabled, true);
    notifyListeners();
    await _syncEngine();
    return true;
  }

  Future<void> setPreset(String id) async {
    final next = motionPresetById(id);
    if (next.id == _presetId) return;
    _presetId = next.id;
    director.setPreset(next.id);
    await _persistString(_prefPreset, next.id);
    notifyListeners();
  }

  Future<void> setSensitivity(int value) async {
    final v = value.clamp(0, 100);
    _sensitivity = v;
    _analyzer.gateDb = gateDbForSensitivity(v);
    await _persistInt(_prefSensitivity, v);
    notifyListeners();
  }

  Future<void> setStrengthPercent(int value) async {
    final v = value.clamp(30, 130);
    _strengthPercent = v;
    director.strengthScale = v / 100.0;
    await _persistInt(_prefStrength, v);
    notifyListeners();
  }

  Future<void> _persistBool(String key, bool v) async {
    try {
      await (_prefs ?? await SharedPreferences.getInstance()).setBool(key, v);
    } catch (_) {
      _notice = '设置没能保存到本机，下次启动可能需要重新打开';
    }
  }

  Future<void> _persistString(String key, String v) async {
    try {
      await (_prefs ?? await SharedPreferences.getInstance()).setString(key, v);
    } catch (_) {
      _notice = '设置没能保存到本机';
    }
  }

  Future<void> _persistInt(String key, int v) async {
    try {
      await (_prefs ?? await SharedPreferences.getInstance()).setInt(key, v);
    } catch (_) {
      _notice = '设置没能保存到本机';
    }
  }

  Future<void> _syncEngine() async {
    if (_debugMode) return;
    final want = _enabled && supported && _playing && hasListeners;
    if (want == _engineOn && !_starting) {
      if (!want) return;
    }
    if (want && !_engineOn && !_starting) {
      await _startEngine();
    } else if (!want && _engineOn) {
      await _stopEngine();
    }
  }

  Future<void> _startEngine() async {
    _starting = true;
    _receivedFrames = 0;
    _notice = null;
    _analyzer.reset();
    director.clear();
    _featureSub?.cancel();
    _featureSub = _features.receiveBroadcastStream().listen(
          _onFeature,
          onError: (Object e) {
            _notice = '频段特征通道出错，已退回歌词轻颤';
            if (hasListeners) notifyListeners();
          },
        );
    try {
      await _control.invokeMethod<bool>('enable', true);
      _engineOn = true;
    } on MissingPluginException {
      _notice = '当前安装包没有 PCM 特征通道，已退回歌词轻颤';
      await _featureSub?.cancel();
      _featureSub = null;
      _engineOn = false;
      _starting = false;
      if (hasListeners) notifyListeners();
      return;
    } on PlatformException catch (e) {
      _notice = '解码特征读取失败（${e.code}），已退回歌词轻颤';
      _engineOn = false;
      _starting = false;
      if (hasListeners) notifyListeners();
      return;
    }
    _starting = false;
    _stallTimer?.cancel();
    _stallTimer = Timer(const Duration(milliseconds: 1200), () async {
      if (_engineOn && _receivedFrames == 0) {
        _notice = '没有收到解码后的音频数据，已退回歌词轻颤';
        _engineOn = false;
        await _featureSub?.cancel();
        _featureSub = null;
        try {
          await _control.invokeMethod<bool>('disable', true);
        } catch (_) {
          // 通道已卸载时无需继续停流。
        }
        if (hasListeners) notifyListeners();
      }
    });
    if (hasListeners) notifyListeners();
  }

  Future<void> _stopEngine() async {
    _stallTimer?.cancel();
    _stallTimer = null;
    await _featureSub?.cancel();
    _featureSub = null;
    final wasOn = _engineOn;
    _engineOn = false;
    _receivedFrames = 0;
    _notice = null;
    if (wasOn) {
      try {
        await _control.invokeMethod<bool>('disable', true);
      } catch (_) {
        // 原生已随页面卸载而停流时不强求回调成功。
      }
    }
    _analyzer.reset();
    director.clear();
    if (hasListeners) notifyListeners();
  }

  void _onFeature(Object? raw) {
    final f = AudioFeatures.fromMap(raw);
    if (f == null) return;
    _receivedFrames++;
    if (_receivedFrames == 1) {
      _stallTimer?.cancel();
      _notice = null;
    }
    _consume(f);
    notifyListeners();
  }

  void _consume(AudioFeatures f) {
    if (f.isReset) director.clear();
    final events = _analyzer.feed(f);
    for (final ev in events) {
      director.beat(ev, nowUs: director.nowUs());
    }
    director.updateSpectrum(f.bands, nowUs: director.nowUs());
  }

  @visibleForTesting
  void debugConfigure({
    bool enabled = true,
    String presetId = 'heart',
    int sensitivity = 50,
    int strengthPercent = 100,
  }) {
    _debugMode = true;
    _enabled = enabled;
    _presetId = motionPresetById(presetId).id;
    _sensitivity = sensitivity.clamp(0, 100);
    _strengthPercent = strengthPercent.clamp(30, 130);
    _analyzer.gateDb = gateDbForSensitivity(_sensitivity);
    director.setPreset(_presetId);
    director.strengthScale = strength;
    _analyzer.reset();
    director.clear();
    _notice = null;
    _receivedFrames = enabled ? 1 : 0;
    _engineOn = enabled;
    notifyListeners();
  }

  @visibleForTesting
  void debugFeed(AudioFeatures f) {
    _receivedFrames++;
    _consume(f);
    notifyListeners();
  }

  @visibleForTesting
  void debugReset() {
    _receivedFrames = 0;
    _analyzer.reset();
    director.clear();
    notifyListeners();
  }

  @visibleForTesting
  void debugStop() {
    _debugMode = false;
    _enabled = false;
    _engineOn = false;
    _notice = null;
    _analyzer.reset();
    director.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    _featureSub?.cancel();
    for (final sub in _playerSubs) {
      sub.cancel();
    }
    _playerSubs.clear();
    director.clear();
    super.dispose();
  }
}
