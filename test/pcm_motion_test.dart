import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_features.dart';
import 'package:kiko_local/src/services/audio_motion_controller.dart';
import 'package:kiko_local/src/services/beat_analyzer.dart';
import 'package:kiko_local/src/services/motion_director.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<double> _flat(double db) => List<double>.filled(24, db);

/// 24 个频带按 30Hz..16kHz 对数分布：约 7/4/5/5/3 组。
List<double> _groups({
  required double bass,
  required double lowMid,
  required double mid,
  required double pres,
  required double air,
}) {
  final out = <double>[];
  out.addAll(List.filled(7, bass));
  out.addAll(List.filled(4, lowMid));
  out.addAll(List.filled(5, mid));
  out.addAll(List.filled(5, pres));
  out.addAll(List.filled(3, air));
  return out;
}

AudioFeatures _f({
  required double rms,
  required List<double> bands,
  required int frame,
  double balance = 0,
  bool reset = false,
}) =>
    AudioFeatures(
      rmsDb: rms,
      bands: bands,
      balance: balance,
      tUs: frame * 20000,
      seq: frame + 1,
      isReset: reset,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('预设目录', () {
    test('九套预设、ID 唯一、都有可见名称和至少一个基元', () {
      expect(kMotionPresets.length, 9);
      expect(kMotionPresets.map((p) => p.id).toSet().length, 9);
      for (final p in kMotionPresets) {
        expect(p.name.trim(), isNotEmpty);
        expect(p.weights, isNotEmpty);
        for (final w in p.weights.values) {
          expect(w, inInclusiveRange(0.0, 1.0));
        }
      }
      expect(kMotionPresets.first.id, 'heart');
      expect(kMotionPresets.last.id, 'full');
    });

    test('未知或损坏的预设 ID 回退到心跳', () {
      expect(motionPresetById(null).id, 'heart');
      expect(motionPresetById('').id, 'heart');
      expect(motionPresetById('nope').id, 'heart');
      expect(motionPresetById('ripple').id, 'ripple');
    });
  });

  group('MotionDirector 包络与预设', () {
    test('心跳只在底鼓后放大，40ms 附近接近峰值，2.5s 后静止', () {
      final d = MotionDirector(clock: () => 1000000)..setPreset('heart');
      d.beat(const BeatEvent(kind: BeatKind.kick, strength: 1, atUs: 1000000, rmsDb: -12));
      final peak = d.snapshot(nowUs: 1040000);
      expect(peak.scale, greaterThan(1.02));
      expect(peak.dy, 0);
      expect(peak.dx, 0);
      final later = d.snapshot(nowUs: 3500000);
      expect(later.scale, closeTo(1.0, 0.0006));
      expect(later.isStill, isTrue);
    });

    test('全军出击叠加缩放、回弹、摇摆、旋转、倾斜、柔光、涟漪与色彩', () {
      final d = MotionDirector(clock: () => 2000000)..setPreset('full');
      d.beat(const BeatEvent(kind: BeatKind.kick, strength: 1, atUs: 2000000, rmsDb: -10));
      d.beat(const BeatEvent(kind: BeatKind.snare, strength: 1, atUs: 2000000, rmsDb: -15));
      d.beat(const BeatEvent(kind: BeatKind.hat, strength: 1, atUs: 2000000, rmsDb: -18));
      final s = d.snapshot(nowUs: 2040000);
      expect(s.scale, greaterThan(1.01));
      expect(s.dy, greaterThan(0.05));
      expect(s.dx.abs(), greaterThan(0.05));
      expect(s.rotationZ.abs(), greaterThan(0.0005));
      expect(s.tiltX.abs() + s.tiltY.abs(), greaterThan(0.001));
      expect(s.glow, greaterThan(0.01));
      expect(s.ripples, isNotEmpty);
      expect(s.saturation, greaterThan(0.001));
    });

    test('涟漪随时间向外扩并消失，最多两圈', () {
      final d = MotionDirector(clock: () => 0)..setPreset('ripple');
      for (var i = 0; i < 4; i++) {
        d.beat(BeatEvent(kind: BeatKind.kick, strength: 1, atUs: i * 100000, rmsDb: -10),
            nowUs: i * 100000);
      }
      final early = d.snapshot(nowUs: 300000);
      final r0 = early.ripples.first.radius;
      expect(early.ripples.length, lessThanOrEqualTo(2));
      final mid = d.snapshot(nowUs: 380000);
      expect(mid.ripples.first.radius, greaterThan(r0));
      final gone = d.snapshot(nowUs: 900000);
      expect(gone.ripples, isEmpty);
    });

    test('强度倍率按比例缩放幅度，并夹在 0.3..1.3', () {
      final a = MotionDirector(clock: () => 0)..setPreset('heart');
      final b = MotionDirector(clock: () => 0)..setPreset('heart');
      b.strengthScale = 2.0;
      expect(b.strengthScale, 1.3);
      b.strengthScale = 0.5;
      for (final d in [a, b]) {
        d.beat(const BeatEvent(kind: BeatKind.kick, strength: 1, atUs: 0, rmsDb: -10), nowUs: 0);
      }
      final sa = a.snapshot(nowUs: 40000).scale - 1.0;
      final sb = b.snapshot(nowUs: 40000).scale - 1.0;
      expect(sa, greaterThan(0));
      expect(sb / sa, closeTo(0.5, 0.02));
    });

    test('频谱条从 24 频带生成 8 根，静音归零', () {
      final d = MotionDirector(clock: () => 0)..setPreset('spectrum');
      final loudBands = <double>[];
      for (var i = 0; i < 24; i++) {
        loudBands.add(i < 8 ? -20 : -70);
      }
      d.updateSpectrum(loudBands, nowUs: 0);
      for (var i = 0; i <= 10; i++) {
        d.tick(nowUs: i * 20000);
      }
      final bars = d.snapshot(nowUs: 200000).bars;
      expect(bars.length, 8);
      expect(bars[0], greaterThan(0.2));
      d.updateSpectrum(_flat(-120), nowUs: 400000);
      for (var i = 0; i < 120; i++) {
        d.tick(nowUs: 400000 + i * 20000);
      }
      expect(d.snapshot(nowUs: 2900000).bars.every((b) => b < 0.02), isTrue);
    });
  });

  group('BeatAnalyzer', () {
    test('门槛灵敏度映射：0→-22 上限，100→-45 下限，默认 50→-33.5', () {
      expect(gateDbForSensitivity(0), -22);
      expect(gateDbForSensitivity(100), -45);
      expect(gateDbForSensitivity(50), closeTo(-33.5, 0.001));
      expect(gateDbForSensitivity(-30), -22);
      expect(gateDbForSensitivity(250), -45);
    });

    test('低于门槛的起伏、持续大音量垫音都不触发', () {
      final b = BeatAnalyzer();
      var n = 0;
      for (var i = 0; i < 80; i++) {
        final events = b.feed(_f(
          rms: i.isEven ? -46 : -44,
          bands: _flat(i.isEven ? -80 : -60),
          frame: n++,
        ));
        expect(events, isEmpty);
      }
      // 恒定的满幅垫音（从第一帧起就在响）：首帧建立基线后没有通量。
      final pad = BeatAnalyzer();
      for (var i = 0; i < 120; i++) {
        final events = pad.feed(_f(
          rms: -12,
          bands: _groups(bass: -20, lowMid: -30, mid: -35, pres: -40, air: -45),
          frame: i,
        ));
        expect(events, isEmpty, reason: '恒定音不该被当成鼓点');
      }
    });

    test('120 BPM 底鼓每 0.5s 恰好一个，冷却期内重复只算一次', () {
      final b = BeatAnalyzer();
      var n = 0;
      final quiet = _flat(-85);
      final kickBands = _groups(bass: -22, lowMid: -34, mid: -60, pres: -75, air: -80);
      for (var i = 0; i < 15; i++) {
        b.feed(_f(rms: -55, bands: quiet, frame: n++));
      }
      final kickAt = <int>[];
      for (var beat = 0; beat < 5; beat++) {
        kickAt.add(n);
        final ev1 = b.feed(_f(rms: -12, bands: kickBands, frame: n++));
        expect(ev1.where((e) => e.kind == BeatKind.kick).length, 1, reason: 'beat $beat');
        // 60ms 后的第二下同频鼓在冷却期内，不应重复触发。
        final ev2 = b.feed(_f(rms: -13, bands: quiet, frame: n++));
        final ev3 = b.feed(_f(rms: -12, bands: kickBands, frame: n++));
        expect([...ev2, ...ev3].where((e) => e.kind == BeatKind.kick), isEmpty);
        for (var j = 0; j < 22; j++) {
          b.feed(_f(rms: -15, bands: quiet, frame: n++));
        }
      }
      for (var i = 1; i < kickAt.length; i++) {
        expect((kickAt[i] - kickAt[i - 1]) * 20000, 500000);
      }
    });

    test('强鼓比弱鼓力度大（同一形状、响度不同）', () {
      AudioFeatures kick(double rms) => _f(
            rms: rms,
            bands: _groups(bass: -22, lowMid: -34, mid: -62, pres: -76, air: -82),
            frame: 0,
          );
      final quiet = _f(rms: -55, bands: _flat(-85), frame: 0);
      double strengthFor(double rms) {
        final b = BeatAnalyzer();
        var n = 0;
        for (var i = 0; i < 15; i++) {
          b.feed(_f(rms: quiet.rmsDb, bands: quiet.bands, frame: n++));
        }
        final raw = kick(rms);
        final ev = b.feed(AudioFeatures(
          rmsDb: raw.rmsDb,
          bands: raw.bands,
          balance: 0,
          tUs: n++ * 20000,
          seq: n,
        ));
        final k = ev.where((e) => e.kind == BeatKind.kick).toList();
        expect(k.length, 1);
        return k.first.strength;
      }

      final strong = strengthFor(-10);
      final weak = strengthFor(-26);
      expect(strong, greaterThan(weak * 1.3));
    });

    test('频谱形状分流：底鼓不冒充军鼓/踩镲，噪声踩镲不冒充底鼓', () {
      final b = BeatAnalyzer();
      var n = 0;
      for (var i = 0; i < 15; i++) {
        b.feed(_f(rms: -55, bands: _flat(-85), frame: n++));
      }
      var ev = b.feed(_f(
        rms: -10,
        bands: _groups(bass: -22, lowMid: -34, mid: -62, pres: -76, air: -82),
        frame: n++,
      ));
      expect(ev.map((e) => e.kind).toSet(), {BeatKind.kick});
      for (var i = 0; i < 20; i++) {
        b.feed(_f(rms: -25, bands: _flat(-70), frame: n++));
      }
      ev = b.feed(_f(
        rms: -20,
        bands: _groups(bass: -70, lowMid: -72, mid: -58, pres: -45, air: -36),
        frame: n++,
      ));
      expect(ev.map((e) => e.kind), contains(BeatKind.hat));
      expect(ev.map((e) => e.kind), isNot(contains(BeatKind.kick)));
      expect(ev.map((e) => e.kind), isNot(contains(BeatKind.snare)));
    });

    test('isReset 后重新建立基线，时间回跳不沿用旧冷却', () {
      final b = BeatAnalyzer();
      var n = 0;
      for (var i = 0; i < 15; i++) {
        b.feed(_f(rms: -55, bands: _flat(-85), frame: n++));
      }
      b.feed(_f(rms: -10, bands: _groups(bass: -22, lowMid: -34, mid: -62, pres: -76, air: -82), frame: n++));
      final reset = b.feed(_f(rms: -120, bands: _flat(-120), frame: 0, reset: true));
      expect(reset, isEmpty);
      for (var i = 1; i <= 15; i++) {
        b.feed(_f(rms: -55, bands: _flat(-85), frame: i));
      }
      final ev = b.feed(_f(
        rms: -10,
        bands: _groups(bass: -22, lowMid: -34, mid: -62, pres: -76, air: -82),
        frame: 16,
      ));
      expect(ev.where((e) => e.kind == BeatKind.kick).length, 1);
    });
  });

  group('AudioFeatures.fromMap', () {
    test('接受原生 24 频带帧，拒绝缺字段或长度不对的帧', () {
      final map = <String, Object?>{
        'rmsDb': -12.5,
        'bands': List<double>.filled(24, -50.0),
        'balance': 0.25,
        'tUs': 123456,
        'seq': 7,
        'isReset': true,
      };
      final f = AudioFeatures.fromMap(map);
      expect(f, isNotNull);
      expect(f!.rmsDb, -12.5);
      expect(f.bands.length, 24);
      expect(f.balance, 0.25);
      expect(f.tUs, 123456);
      expect(f.seq, 7);
      expect(f.isReset, isTrue);
      expect(AudioFeatures.fromMap({...map, 'bands': [1.0, 2.0]}), isNull);
      expect(AudioFeatures.fromMap({...map, 'rmsDb': 'x'}), isNull);
      expect(AudioFeatures.fromMap(null), isNull);
    });
  });

  group('偏好', () {
    test('旧频谱开关迁移到新键、新键存在时不覆盖；默认关闭、心跳、50、100', () async {
      SharedPreferences.setMockInitialValues({'artwork_spectrum_motion': true});
      final old = AudioMotionController();
      await old.init();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('artwork_motion_enabled'), isTrue);
      expect(prefs.containsKey('artwork_spectrum_motion'), isFalse);

      SharedPreferences.setMockInitialValues({
        'artwork_motion_enabled': false,
        'artwork_motion_preset': 'ripple',
        'artwork_motion_sensitivity': 250,
        'artwork_motion_strength': 10,
      });
      final c = AudioMotionController();
      await c.init();
      expect(c.enabled, isFalse);
      expect(c.presetId, 'ripple');
      expect(c.sensitivity, 100, reason: '超界灵敏度夹到 100');
      expect(c.strengthPercent, 30, reason: '超界强度夹到 30');
      expect(c.director.preset.id, 'ripple');

      SharedPreferences.setMockInitialValues({});
      final fresh = AudioMotionController();
      await fresh.init();
      expect(fresh.enabled, isFalse);
      expect(fresh.presetId, 'heart');
      expect(fresh.sensitivity, 50);
      expect(fresh.strengthPercent, 100);
    });

    test('设置预设/灵敏度/强度会持久化，损坏预设名回退心跳', () async {
      SharedPreferences.setMockInitialValues({'artwork_motion_preset': 'broken'});
      final c = AudioMotionController();
      await c.init();
      expect(c.presetId, 'heart');
      await c.setPreset('neon');
      await c.setSensitivity(70);
      await c.setStrengthPercent(120);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('artwork_motion_preset'), 'neon');
      expect(prefs.getInt('artwork_motion_sensitivity'), 70);
      expect(prefs.getInt('artwork_motion_strength'), 120);
      expect(c.director.preset.id, 'neon');
      expect(c.director.strengthScale, 1.2);
    });
  });
}
