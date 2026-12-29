import 'dart:math' as math;

import 'beat_analyzer.dart';

/// 九种互不依赖的画面基元；预设就是它们的权重组合。
enum MotionPrimitive {
  scalePulse,
  recoilY,
  swayX,
  rotateZ,
  tilt3D,
  glowHalo,
  rippleRing,
  spectrumBars,
  colorPulse,
}

/// 一套律动预设：每个基元的权重 0..1（未列出即不启用）。
class MotionPreset {
  const MotionPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.weights,
  });

  final String id;
  final String name;
  final String description;
  final Map<MotionPrimitive, double> weights;

  double weightOf(MotionPrimitive p) => weights[p] ?? 0.0;
}

const List<MotionPreset> kMotionPresets = [
  MotionPreset(
    id: 'heart',
    name: '心跳',
    description: '只随低频鼓点呼吸放大，最克制',
    weights: {MotionPrimitive.scalePulse: 1.0, MotionPrimitive.glowHalo: 0.35},
  ),
  MotionPreset(
    id: 'breathe',
    name: '呼吸',
    description: '更慢更软，适合慢歌和安静伴奏',
    weights: {MotionPrimitive.scalePulse: 0.55, MotionPrimitive.glowHalo: 0.25},
  ),
  MotionPreset(
    id: 'speaker',
    name: '音箱',
    description: '像被低音顶得上下震动，再带一点立体倾斜',
    weights: {
      MotionPrimitive.recoilY: 1.0,
      MotionPrimitive.scalePulse: 0.7,
      MotionPrimitive.tilt3D: 0.35,
    },
  ),
  MotionPreset(
    id: 'groove',
    name: '律动摇摆',
    description: '中频左右摇摆，高频轻轻转动',
    weights: {
      MotionPrimitive.scalePulse: 0.8,
      MotionPrimitive.swayX: 1.0,
      MotionPrimitive.rotateZ: 0.8,
    },
  ),
  MotionPreset(
    id: 'neon',
    name: '霓虹',
    description: '边缘柔光加饱和度脉冲，适合夜景插画',
    weights: {
      MotionPrimitive.glowHalo: 1.0,
      MotionPrimitive.colorPulse: 0.9,
      MotionPrimitive.scalePulse: 0.5,
    },
  ),
  MotionPreset(
    id: 'ripple',
    name: '涟漪',
    description: '每一下低频鼓点向外扩一圈描边',
    weights: {
      MotionPrimitive.rippleRing: 1.0,
      MotionPrimitive.scalePulse: 0.6,
      MotionPrimitive.rotateZ: 0.45,
    },
  ),
  MotionPreset(
    id: 'spectrum',
    name: '频谱共振',
    description: '底部八根频谱条随频带升降，低频带一点脉冲',
    weights: {
      MotionPrimitive.spectrumBars: 1.0,
      MotionPrimitive.glowHalo: 0.4,
      MotionPrimitive.scalePulse: 0.5,
    },
  ),
  MotionPreset(
    id: 'card3d',
    name: '立体卡片',
    description: '画面像一张有透视的卡片随鼓点倾斜',
    weights: {
      MotionPrimitive.tilt3D: 1.0,
      MotionPrimitive.swayX: 0.7,
      MotionPrimitive.scalePulse: 0.45,
    },
  ),
  MotionPreset(
    id: 'full',
    name: '全景',
    description: '九种动静里除频谱条外全部一起上',
    weights: {
      MotionPrimitive.scalePulse: 0.8,
      MotionPrimitive.recoilY: 0.6,
      MotionPrimitive.swayX: 0.7,
      MotionPrimitive.rotateZ: 0.6,
      MotionPrimitive.tilt3D: 0.5,
      MotionPrimitive.glowHalo: 0.6,
      MotionPrimitive.rippleRing: 0.6,
      MotionPrimitive.colorPulse: 0.5,
    },
  ),
];

MotionPreset motionPresetById(String? id) {
  for (final p in kMotionPresets) {
    if (p.id == id) return p;
  }
  return kMotionPresets.first;
}

/// 正在扩散的一圈描边。
class RippleRingState {
  const RippleRingState({
    required this.radius,
    required this.opacity,
    required this.strength,
  });

  final double radius;
  final double opacity;
  final double strength;
}

/// 某一时刻计算出的全部画面数值；不可见时为中性值。
class MotionSnapshot {
  const MotionSnapshot({
    this.scale = 1.0,
    this.dx = 0.0,
    this.dy = 0.0,
    this.rotationZ = 0.0,
    this.tiltX = 0.0,
    this.tiltY = 0.0,
    this.glow = 0.0,
    this.saturation = 0.0,
    this.brightness = 0.0,
    this.bars = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.ripples = const [],
  });

  final double scale;
  final double dx;
  final double dy;
  final double rotationZ;
  final double tiltX;
  final double tiltY;
  final double glow;
  final double saturation;
  final double brightness;
  final List<double> bars;
  final List<RippleRingState> ripples;

  bool get isStill =>
      (scale - 1.0).abs() < 0.0005 &&
      dx.abs() < 0.01 &&
      dy.abs() < 0.01 &&
      rotationZ.abs() < 0.0002 &&
      tiltX.abs() < 0.0002 &&
      tiltY.abs() < 0.0002 &&
      glow < 0.005 &&
      saturation < 0.001 &&
      brightness < 0.001 &&
      bars.every((b) => b < 0.005) &&
      ripples.isEmpty;
}

class _StampedBeat {
  _StampedBeat(this.kind, this.strength, this.atUs, this.sign);

  final BeatKind kind;
  final double strength;
  final int atUs;
  final double sign;
  int _sway = 0;
}

class _RippleSource {
  _RippleSource(this.atUs, this.strength);

  final int atUs;
  final double strength;
}

/// 纯 Dart 的律动合成器：吃鼓点事件和最新频谱，算任意时刻的画面数值。
///
/// 所有动作都是闭式包络（快起、指数回落），没有新的鼓点就只衰减不振荡，
/// 因此静止时数值严格回到中性，不会像固定正弦那样一直颤。
class MotionDirector {
  MotionDirector({int Function()? clock}) : _clock = clock;

  int Function()? _clock;
  final Stopwatch _watch = Stopwatch()..start();

  set clockForTest(int Function()? clock) {
    _clock = clock;
  }

  int nowUs() => _clock?.call() ?? _watch.elapsedMicroseconds;

  MotionPreset _preset = kMotionPresets.first;
  MotionPreset get preset => _preset;

  void setPreset(String? id) {
    final next = motionPresetById(id);
    if (next.id == _preset.id) return;
    _preset = next;
    clear();
  }

  final List<_StampedBeat> _kicks = [];
  final List<_StampedBeat> _snares = [];
  final List<_StampedBeat> _hats = [];
  final List<_StampedBeat> _glowBeats = [];
  final List<_RippleSource> _ripples = [];
  int _lastGlowAtUs = -1 << 40;
  int _swayDir = 1;
  int _rotateDir = 1;
  int _tiltDir = 1;

  static const double _glowIntervalUs = 333000;
  static const int _rippleDurationUs = 280000;
  static const int _maxRippleSources = 2;
  static const int _historyWindowUs = 2000000;

  final List<double> _bars = List<double>.filled(8, 0);
  final List<double> _targetBars = List<double>.filled(8, 0);
  int _lastFeatureUs = -1 << 40;

  /// 清空全部事件和频谱，画面立即回到中性。
  void clear() {
    _kicks.clear();
    _snares.clear();
    _hats.clear();
    _glowBeats.clear();
    _ripples.clear();
    for (var i = 0; i < 8; i++) {
      _bars[i] = 0;
      _targetBars[i] = 0;
    }
    _lastGlowAtUs = -1 << 40;
    _lastFeatureUs = -1 << 40;
  }

  void beat(BeatEvent event, {int? nowUs}) {
    final now = nowUs ?? this.nowUs();
    _prune(now);
    final kind = event.kind;
    final dir = () {
      final d = _tiltDir;
      _tiltDir = -d;
      return d;
    }();
    final stamped = _StampedBeat(kind, event.strength.clamp(0.0, 1.0), now, dir.toDouble());
    switch (kind) {
      case BeatKind.kick:
        _kicks.add(stamped);
        if (_preset.weightOf(MotionPrimitive.rippleRing) > 0) {
          _ripples.add(_RippleSource(now, stamped.strength));
          while (_ripples.length > _maxRippleSources) {
            _ripples.removeAt(0);
          }
        }
        break;
      case BeatKind.snare:
        _swayDir = -_swayDir;
        stamped._sway = _swayDir;
        _snares.add(stamped);
        break;
      case BeatKind.hat:
        stamped._sway = _rotateDir;
        _rotateDir = -_rotateDir;
        _hats.add(stamped);
        break;
    }
    // 中高频事件同时驱动柔光/色彩，但每秒最多三次，避免频闪。
    if (kind != BeatKind.kick || _preset.weightOf(MotionPrimitive.colorPulse) > 0) {
      if (now - _lastGlowAtUs >= _glowIntervalUs) {
        _lastGlowAtUs = now;
        _glowBeats.add(stamped);
      }
    }
  }

  /// 喂入最新的 24 频带电平（dB），换算成 8 根频谱条的目标高度。
  void updateSpectrum(List<double> bands, {int? nowUs}) {
    final now = nowUs ?? this.nowUs();
    _lastFeatureUs = now;
    if (bands.length != 24) return;
    for (var i = 0; i < 8; i++) {
      final a = bands[i * 3];
      final b = bands[i * 3 + 1];
      final c = bands[i * 3 + 2];
      final db = (a + b + c) / 3.0;
      _targetBars[i] = ((db + 72.0) / 62.0).clamp(0.0, 1.0);
    }
  }

  /// 每帧调用：频谱条快升慢落；超过 120 ms 没有新特征就整体回落。
  void tick({int? nowUs}) {
    final now = nowUs ?? this.nowUs();
    final stale = now - _lastFeatureUs > 120000;
    if (stale) {
      for (var i = 0; i < 8; i++) {
        _targetBars[i] = 0;
      }
    }
    for (var i = 0; i < 8; i++) {
      final target = _targetBars[i];
      final current = _bars[i];
      final k = target > current ? 0.5 : 0.12;
      _bars[i] = current + (target - current) * k;
      if (_bars[i] < 0.002) _bars[i] = 0;
    }
  }

  void _prune(int now) {
    _kicks.removeWhere((e) => now - e.atUs > _historyWindowUs || e.atUs > now + 50000);
    _snares.removeWhere((e) => now - e.atUs > _historyWindowUs || e.atUs > now + 50000);
    _hats.removeWhere((e) => now - e.atUs > _historyWindowUs || e.atUs > now + 50000);
    _glowBeats.removeWhere((e) => now - e.atUs > _historyWindowUs || e.atUs > now + 50000);
    _ripples.removeWhere((r) => now - r.atUs > _rippleDurationUs || r.atUs > now + 50000);
    while (_kicks.length > 6) _kicks.removeAt(0);
    while (_snares.length > 6) _snares.removeAt(0);
    while (_hats.length > 6) _hats.removeAt(0);
  }

  /// 测一个事件对画面的贡献。覆盖值（glow、bars）用最大值，其余累加并设上限。
  MotionSnapshot snapshot({int? nowUs}) {
    final now = nowUs ?? this.nowUs();
    final s = _strengthScale;
    double scale = 1.0;
    double dx = 0.0;
    double dy = 0.0;
    double rot = 0.0;
    double tiltX = 0.0;
    double tiltY = 0.0;
    double glow = 0.0;
    double sat = 0.0;
    double brightness = 0.0;

    final wScale = _preset.weightOf(MotionPrimitive.scalePulse);
    final wRecoil = _preset.weightOf(MotionPrimitive.recoilY);
    final wSway = _preset.weightOf(MotionPrimitive.swayX);
    final wRot = _preset.weightOf(MotionPrimitive.rotateZ);
    final wTilt = _preset.weightOf(MotionPrimitive.tilt3D);
    final wGlow = _preset.weightOf(MotionPrimitive.glowHalo);
    final wColor = _preset.weightOf(MotionPrimitive.colorPulse);
    final wRipple = _preset.weightOf(MotionPrimitive.rippleRing);
    final wBars = _preset.weightOf(MotionPrimitive.spectrumBars);

    final isBreathe = _preset.id == 'breathe';
    final scaleTau = isBreathe ? 350.0 : 180.0;

    for (final e in _kicks) {
      final age = now - e.atUs;
      if (age < 0) continue;
      final p = _envelope(age, 35, scaleTau);
      if (wScale > 0) {
        scale += 0.045 * wScale * e.strength * p * s;
      }
      if (wRecoil > 0) {
        dy += 3.0 * wRecoil * e.strength * _envelope(age, 25, 110) * s;
      }
      if (wTilt > 0) {
        tiltX += 0.045 * wTilt * e.strength * _envelope(age, 40, 220) * e.sign * s;
      }
      if (wColor > 0) {
        final c = _envelope(age, 25, 150);
        sat += 0.08 * wColor * e.strength * c * s;
        brightness += 0.04 * wColor * e.strength * c * s;
      }
    }
    for (final e in _snares) {
      final age = now - e.atUs;
      if (age < 0) continue;
      final sway = (e._sway == 0 ? 1 : e._sway).toDouble();
      if (wSway > 0) {
        dx += 2.4 * wSway * e.strength * _envelope(age, 30, 120) * sway * s;
      }
      if (wTilt > 0) {
        tiltY += 0.045 * wTilt * e.strength * _envelope(age, 40, 220) * e.sign * s;
      }
    }
    for (final e in _hats) {
      final age = now - e.atUs;
      if (age < 0) continue;
      final dir = (e._sway == 0 ? 1 : e._sway).toDouble();
      if (wRot > 0) {
        rot += 0.9 * math.pi / 180.0 * wRot * e.strength * _envelope(age, 20, 160) * dir * s;
      }
      if (wColor > 0) {
        sat += 0.03 * wColor * e.strength * _envelope(age, 20, 140) * s;
      }
    }
    if (wGlow > 0) {
      for (final e in _glowBeats) {
        final age = now - e.atUs;
        if (age < 0) continue;
        final v = wGlow * e.strength * _envelope(age, 40, 200) * s;
        if (v > glow) glow = v;
      }
    }

    final ripples = <RippleRingState>[];
    if (wRipple > 0) {
      for (final r in _ripples) {
        final age = now - r.atUs;
        if (age < 0 || age >= _rippleDurationUs) continue;
        final p = age / _rippleDurationUs;
        final eased = 1 - (1 - p) * (1 - p);
        ripples.add(RippleRingState(
          radius: 12.0 * eased * (0.6 + 0.4 * wRipple),
          opacity: (1 - p) * 0.55 * wRipple * r.strength * s,
          strength: r.strength,
        ));
      }
    }

    scale = scale.clamp(0.97, 1.06);
    dx = dx.clamp(-4.0, 4.0);
    dy = dy.clamp(-4.0, 4.0);
    glow = glow.clamp(0.0, 1.0);
    sat = sat.clamp(0.0, 0.12);
    brightness = brightness.clamp(0.0, 0.07);

    final bars = List<double>.generate(8, (i) => (_bars[i] * wBars).clamp(0.0, 1.0));
    return MotionSnapshot(
      scale: scale,
      dx: dx,
      dy: dy,
      rotationZ: rot,
      tiltX: tiltX,
      tiltY: tiltY,
      glow: glow,
      saturation: sat,
      brightness: brightness,
      bars: bars,
      ripples: ripples,
    );
  }

  /// 当前总体强度（0.3..1.3），默认 1.0；只放大主动效，不放大小幅漂移。
  double get strengthScale => _strengthScale;

  double strengthOf() => _strengthScale;

  double _strengthScale = 1.0;
  set strengthScale(double v) => _strengthScale = v.clamp(0.3, 1.3);
  @override
  String toString() => 'MotionDirector(${_preset.id})';
}

/// 快起慢落：age 从 0 开始，attack 毫秒内线性升到 1，之后按 tau 指数回落。
double _envelope(int ageUs, double attackMs, double tauMs) {
  final ageMs = ageUs / 1000.0;
  if (ageMs <= 0) return 0;
  if (ageMs < attackMs) return ageMs / attackMs;
  return math.exp(-(ageMs - attackMs) / tauMs);
}
