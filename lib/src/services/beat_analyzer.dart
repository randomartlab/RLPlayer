import 'dart:math' as math;

import '../models/audio_features.dart';

/// 鼓点类型：低频鼓、中频军鼓/响指、高频踩镲。
enum BeatKind { kick, snare, hat }

/// 一次超过自适应阈值的起音事件；[strength] 为 0..1。
class BeatEvent {
  const BeatEvent({
    required this.kind,
    required this.strength,
    required this.atUs,
    required this.rmsDb,
  });

  final BeatKind kind;
  final double strength;
  final int atUs;
  final double rmsDb;

  @override
  String toString() =>
      'BeatEvent(${kind.name}, strength=${strength.toStringAsFixed(2)}, atUs=$atUs)';
}

/// 灵敏度 0..100 映射成绝对响度门槛：0 → -22 dBFS，100 → -45 dBFS。
double gateDbForSensitivity(int sensitivity) {
  final s = sensitivity.clamp(0, 100) / 100.0;
  return -22.0 + (-45.0 + 22.0) * s;
}

/// 把连续 PCM 特征流变成离散的鼓点事件。
///
/// 判定分两层：
/// 1. 绝对响度门槛：低于 [gateDb] 的帧一律不产生事件（不再自动增益把轻音拉满）；
/// 2. 谱通量起音：一个频组的能量相对上一帧的涨幅，必须超过它自己最近 60 帧
///    （约 1.2 秒）的中位数 + 1.8×最大(中位绝对偏差, 0.5 dB)，且绝对涨幅至少
///    3 dB。持续垫音在一秒后阈值会跟上，不再触发。
///
/// 同类事件有冷却（低频/中频 130 ms，高频 90 ms），全局冷却 90 ms；同一帧里
/// 不同频组可以各自触发一次（常见的鼓 + 踩镲齐奏）。
class BeatAnalyzer {
  BeatAnalyzer({double gateDb = -33.5}) : _gateDb = gateDb;

  static const int _historyFrames = 60;
  static const double _minThresholdDb = 3.0;
  static const double _thresholdK = 1.8;
  static const double _madFloorDb = 0.5;
  static const double _minFluxDb = 0.5;
  static const double _minOnset = 0.25;
  static const int _sameKindCooldownUs = 130000;
  static const int _hatCooldownUs = 90000;
  static const int _globalCooldownUs = 90000;

  double _gateDb;
  double get gateDb => _gateDb;
  set gateDb(double value) => _gateDb = value;

  static final List<List<int>> _groupBins = _buildGroups();

  double? _prevBass;
  double? _prevLowMid;
  double? _prevMid;
  double? _prevPres;
  double? _prevAir;

  final List<List<double>> _fluxHistory = [
    <double>[],
    <double>[],
    <double>[],
  ];
  final List<int> _lastKindUs = [-1 << 40, -1 << 40, -1 << 40];
  int _lastAnyUs = -1 << 40;
  int _lastSeq = -1;

  void reset() {
    _prevBass = null;
    _prevLowMid = null;
    _prevMid = null;
    _prevPres = null;
    _prevAir = null;
    for (final h in _fluxHistory) {
      h.clear();
    }
    for (var i = 0; i < _lastKindUs.length; i++) {
      _lastKindUs[i] = -1 << 40;
    }
    _lastAnyUs = -1 << 40;
    _lastSeq = -1;
  }

  List<BeatEvent> feed(AudioFeatures f) {
    if (f.isReset) reset();
    if (f.bands.length != AudioFeatures.bandCount) return const [];
    if (_lastSeq >= 0 && f.seq > _lastSeq + 1) {
      // 丢了帧：清掉上一帧电平，避免把缺失期间的落差当成一次鼓点。
      _prevBass = null;
      _prevLowMid = null;
      _prevMid = null;
      _prevPres = null;
      _prevAir = null;
    }
    _lastSeq = f.seq;

    final levels = _groupLevels(f.bands);
    final prev = [_prevBass, _prevLowMid, _prevMid, _prevPres, _prevAir];
    _prevBass = levels[0];
    _prevLowMid = levels[1];
    _prevMid = levels[2];
    _prevPres = levels[3];
    _prevAir = levels[4];
    if (prev.any((v) => v == null)) {
      for (final h in _fluxHistory) {
        _push(h, 0);
      }
      return const [];
    }

    final gflux = List<double>.generate(
      5,
      (i) => math.max(0.0, levels[i] - prev[i]!),
      growable: false,
    );
    final kickFlux = gflux[0];
    final snareFlux = math.max(gflux[1] * 0.5 + gflux[2], gflux[2]);
    final hatFlux = math.max(gflux[3], gflux[4]);

    if (f.rmsDb < _gateDb) {
      _push(_fluxHistory[0], 0);
      _push(_fluxHistory[1], 0);
      _push(_fluxHistory[2], 0);
      return const [];
    }

    final fluxes = [kickFlux, snareFlux, hatFlux];
    // 安静时的噪声尾巴（例如踩镲衰减到末段）可能刚从门槛附近起伏，但频谱
    // 已经摊平、没有哪个组明显高于底噪；这种帧看着像通量跳变，实际不足以
    // 当成鼓点。要求最响的频组至少比门槛高 10 dB（频谱峰值口径）。
    final peakLevel = levels.reduce(math.max);
    if (peakLevel < _gateDb - 10.0) {
      _push(_fluxHistory[0], 0);
      _push(_fluxHistory[1], 0);
      _push(_fluxHistory[2], 0);
      return const [];
    }
    // 频谱形状决定这是哪一类鼓：整首从静音突然响起时三组通量都会很大，
    // 只看通量会把一下底鼓同时认成底鼓+军鼓+踩镲，所以再加形状门槛：
    // 底鼓要求低频组是主峰；军鼓要求中频不比低频低太多；踩镲要求高频组
    // 站得住。齐奏（如底鼓+踩镲同时）仍可各触发一次。
    final shape = <bool>[
      levels[0] >= levels[2] + 4.0,
      levels[2] >= levels[0] - 12.0 && levels[2] >= levels[4] - 2.0,
      math.max(levels[3], levels[4]) >= levels[0] - 18.0,
    ];
    final events = <BeatEvent>[];
    final lastAnyBefore = _lastAnyUs;
    for (var k = 0; k < 3; k++) {
      if (!shape[k]) {
        _push(_fluxHistory[k], 0);
        continue;
      }
      final flux = fluxes[k];
      final history = _fluxHistory[k];
      final threshold = _thresholdFor(history);
      _push(history, flux);
      if (flux < _minFluxDb) continue;
      final onset = ((flux - threshold) / (threshold + 1.0)).clamp(0.0, 1.0);
      if (onset < _minOnset) continue;
      final loudness = ((f.rmsDb - _gateDb) / 12.0).clamp(0.3, 1.0);
      final strength = (onset * loudness).clamp(0.0, 1.0);
      final kind = BeatKind.values[k];
      final sameCooldown =
          kind == BeatKind.hat ? _hatCooldownUs : _sameKindCooldownUs;
      if (f.tUs - _lastKindUs[k] < sameCooldown) continue;
      if (f.tUs - lastAnyBefore < _globalCooldownUs) continue;
      _lastKindUs[k] = f.tUs;
      events.add(BeatEvent(
        kind: kind,
        strength: strength,
        atUs: f.tUs,
        rmsDb: f.rmsDb,
      ));
    }
    if (events.isNotEmpty) _lastAnyUs = f.tUs;
    return events;
  }

  double _thresholdFor(List<double> history) {
    if (history.isEmpty) return 6.0;
    final sorted = List<double>.from(history)..sort();
    final median = sorted[sorted.length ~/ 2];
    final deviations = history.map((v) => (v - median).abs()).toList()..sort();
    final mad = deviations[deviations.length ~/ 2];
    final threshold = median + _thresholdK * math.max(mad, _madFloorDb);
    return math.max(threshold, _minThresholdDb);
  }

  void _push(List<double> history, double v) {
    history.add(v);
    if (history.length > _historyFrames) history.removeAt(0);
  }

  /// 把 24 个对数频带各自转换成 5 个语义频组的平均功率电平。
  static List<double> _groupLevels(List<double> bands) {
    final out = List<double>.filled(5, -120.0);
    for (var g = 0; g < 5; g++) {
      final bins = _groupBins[g];
      double power = 0;
      for (final b in bins) {
        power += math.pow(10.0, bands[b] / 10.0).toDouble();
      }
      out[g] = 10.0 * math.log(math.max(power / bins.length, 1e-12)) / math.ln10;
    }
    return out;
  }

  static List<List<int>> _buildGroups() {
    final groups = List.generate(5, (_) => <int>[]);
    for (var i = 0; i < AudioFeatures.bandCount; i++) {
      final center = 30.0 * math.pow(16000.0 / 30.0, (i + 0.5) / 24.0);
      if (center < 160) {
        groups[0].add(i);
      } else if (center < 400) {
        groups[1].add(i);
      } else if (center < 2000) {
        groups[2].add(i);
      } else if (center < 6000) {
        groups[3].add(i);
      } else {
        groups[4].add(i);
      }
    }
    return groups;
  }
}
