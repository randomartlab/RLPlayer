import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轻量均衡器（v1.17）：频段曲线 + 出厂预设 + 自定义预设存储。
///
/// 设备真实频段由 Android 系统 Equalizer 给出（各机型 5~10 段、中心频率不同），
/// 这里只保存「标准 10 段 Hz → dB」曲线，落到设备时按对数频率插值。
/// 非 Android 平台（含 macOS）没有系统均衡器，设置照常保存但不生效。

/// 标准十段中心频率（Hz），与 Neiro 十段 EQ 对齐（31 Hz – 16 kHz）。
const List<double> kEqualizerFrequencies = [
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// 增益上下限（dB）。
const double kEqualizerMinDb = -12.0;
const double kEqualizerMaxDb = 12.0;

/// 自定义预设上限 / 名称长度上限（对齐竞品）。
const int kEqualizerMaxCustomPresets = 30;
const int kEqualizerMaxNameLength = 24;

class EqualizerPreset {
  const EqualizerPreset({
    required this.id,
    required this.name,
    required this.gains,
    this.builtIn = false,
  });

  final String id;
  final String name;

  /// 与 [kEqualizerFrequencies] 等长的 dB 曲线。
  final List<double> gains;
  final bool builtIn;

  bool get isFlat => gains.every((g) => g == 0);

  EqualizerPreset copyWith({String? id, String? name, List<double>? gains}) =>
      EqualizerPreset(
        id: id ?? this.id,
        name: name ?? this.name,
        gains: gains ?? this.gains,
        builtIn: builtIn,
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'gains': gains};

  static EqualizerPreset? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final gains = raw['gains'];
    if (id is! String || id.isEmpty || name is! String) return null;
    if (gains is! List || gains.length != kEqualizerFrequencies.length) {
      return null;
    }
    final parsed = <double>[];
    for (final g in gains) {
      if (g is! num || !g.isFinite) return null;
      parsed.add(g.toDouble().clamp(kEqualizerMinDb, kEqualizerMaxDb));
    }
    final cleanName = name.trim();
    if (cleanName.isEmpty) return null;
    return EqualizerPreset(
      id: id,
      name: cleanName.length > kEqualizerMaxNameLength
          ? cleanName.substring(0, kEqualizerMaxNameLength)
          : cleanName,
      gains: List.unmodifiable(parsed),
    );
  }

  /// 把这条标准 10 段曲线采样到设备真实频段（对数频率线性插值）。
  List<double> gainsForFrequencies(List<double> centerFrequencies) {
    if (centerFrequencies.isEmpty) return const [];
    return [
      for (final f in centerFrequencies) sampleGainAt(f),
    ];
  }

  /// 任意频率处的增益：两端夹取，中间按 log10(f) 线性插值。
  double sampleGainAt(double frequency) {
    final f = frequency <= 0 ? 1.0 : frequency;
    if (f <= kEqualizerFrequencies.first) return gains.first;
    if (f >= kEqualizerFrequencies.last) return gains.last;
    final lf = math.log(f) / math.ln10;
    for (var i = 0; i < kEqualizerFrequencies.length - 1; i++) {
      final a = kEqualizerFrequencies[i];
      final b = kEqualizerFrequencies[i + 1];
      if (f <= b) {
        final la = math.log(a) / math.ln10;
        final lb = math.log(b) / math.ln10;
        final t = (lf - la) / (lb - la);
        return gains[i] + (gains[i + 1] - gains[i]) * t;
      }
    }
    return gains.last;
  }
}

class EqualizerPresets {
  static const EqualizerPreset flat = EqualizerPreset(
    id: 'flat',
    name: '直通',
    gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    builtIn: true,
  );

  static const EqualizerPreset warm = EqualizerPreset(
    id: 'warm',
    name: '贴耳温润',
    gains: [3, 3, 2.5, 2, 1, 0.5, 0, -0.5, -1, -1.5],
    builtIn: true,
  );

  static const EqualizerPreset sleep = EqualizerPreset(
    id: 'sleep',
    name: '深度助眠',
    gains: [-2, -1, 0.5, 2, 2.5, 2, 0.5, -2, -4, -6],
    builtIn: true,
  );

  static const EqualizerPreset vocal = EqualizerPreset(
    id: 'vocal',
    name: '清晰人声',
    gains: [-3, -2.5, -1, 0, 2, 3.5, 3, 1.5, 0, -1],
    builtIn: true,
  );

  static const List<EqualizerPreset> builtIn = [flat, warm, sleep, vocal];

  static EqualizerPreset? byId(String id) {
    for (final p in builtIn) {
      if (p.id == id) return p;
    }
    return null;
  }
}

class EqualizerSettings {
  const EqualizerSettings({
    this.enabled = false,
    this.presetId = 'flat',
    this.customPresets = const [],
  });

  final bool enabled;
  final String presetId;
  final List<EqualizerPreset> customPresets;

  /// 当前生效的预设：自定义优先，其次出厂，找不到回落直通。
  EqualizerPreset get activePreset {
    for (final p in customPresets) {
      if (p.id == presetId) return p;
    }
    return EqualizerPresets.byId(presetId) ?? EqualizerPresets.flat;
  }

  List<EqualizerPreset> get allPresets => [
    ...EqualizerPresets.builtIn,
    ...customPresets,
  ];

  EqualizerSettings copyWith({
    bool? enabled,
    String? presetId,
    List<EqualizerPreset>? customPresets,
  }) => EqualizerSettings(
    enabled: enabled ?? this.enabled,
    presetId: presetId ?? this.presetId,
    customPresets: customPresets ?? this.customPresets,
  );
}

class EqualizerStore extends ChangeNotifier {
  static const String _enabledKey = 'eq_enabled';
  static const String _presetKey = 'eq_preset_id';
  static const String _customKey = 'eq_custom_presets';

  static final EqualizerStore instance = EqualizerStore._();

  EqualizerSettings _settings = const EqualizerSettings();
  EqualizerSettings get current => _settings;

  bool _changedLocally = false;
  late final Future<void> _ready;
  EqualizerStore._() {
    _ready = _load();
  }

  Future<void> get ready => _ready;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_changedLocally) return;
      final raw = prefs.getString(_customKey);
      final custom = <EqualizerPreset>[];
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            for (final item in decoded) {
              if (custom.length >= kEqualizerMaxCustomPresets) break;
              final p = EqualizerPreset.fromJson(item);
              if (p != null) custom.add(p);
            }
          }
        } catch (e) {
          debugPrint('[EQ] 自定义预设解析失败，忽略：$e');
        }
      }
      final stored = EqualizerSettings(
        enabled: prefs.getBool(_enabledKey) ?? false,
        presetId: prefs.getString(_presetKey) ?? 'flat',
        customPresets: List.unmodifiable(custom),
      );
      // 预设 id 不存在时回落直通，避免设置被改坏后无预设。
      _settings = stored.activePreset.id == stored.presetId
          ? stored
          : stored.copyWith(presetId: 'flat');
      notifyListeners();
    } catch (e) {
      debugPrint('[EQ] 设置读取失败，使用默认值：$e');
    }
  }

  Future<void> _apply(EqualizerSettings next) async {
    _changedLocally = true;
    _settings = next;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, next.enabled);
      await prefs.setString(_presetKey, next.presetId);
      await prefs.setString(
        _customKey,
        jsonEncode([for (final p in next.customPresets) p.toJson()]),
      );
    } catch (e) {
      debugPrint('[EQ] 设置保存失败：$e');
    }
  }

  Future<void> setEnabled(bool enabled) =>
      _apply(_settings.copyWith(enabled: enabled));

  Future<void> selectPreset(String id) =>
      _apply(_settings.copyWith(presetId: id));

  static String _cleanName(String name) {
    var n = name.trim();
    if (n.isEmpty) n = '我的预设';
    if (n.length > kEqualizerMaxNameLength) {
      n = n.substring(0, kEqualizerMaxNameLength);
    }
    return n;
  }

  /// 保存一条自定义预设；返回新预设（满 30 条或从旧预设 fork 时可能为 null）。
  Future<EqualizerPreset?> saveCustom({
    String? id,
    required String name,
    required List<double> gains,
  }) async {
    final custom = [..._settings.customPresets];
    final clean = [
      for (final g in gains.take(kEqualizerFrequencies.length))
        g.clamp(kEqualizerMinDb, kEqualizerMaxDb).toDouble(),
    ];
    while (clean.length < kEqualizerFrequencies.length) {
      clean.add(0);
    }
    final presetId = id ??
        'custom_${DateTime.now().microsecondsSinceEpoch}';
    final existing = custom.indexWhere((p) => p.id == presetId);
    final preset = EqualizerPreset(
      id: presetId,
      name: _cleanName(name),
      gains: List.unmodifiable(clean),
    );
    if (existing >= 0) {
      custom[existing] = preset;
    } else {
      if (custom.length >= kEqualizerMaxCustomPresets) return null;
      custom.add(preset);
    }
    await _apply(
      _settings.copyWith(presetId: preset.id, customPresets: List.unmodifiable(custom)),
    );
    return preset;
  }

  Future<bool> deleteCustom(String id) async {
    final custom = [..._settings.customPresets];
    final before = custom.length;
    custom.removeWhere((p) => p.id == id);
    if (custom.length == before) return false;
    await _apply(
      _settings.copyWith(
        customPresets: List.unmodifiable(custom),
        presetId: _settings.presetId == id ? 'flat' : _settings.presetId,
      ),
    );
    return true;
  }

  @visibleForTesting
  void debugReset() {
    _settings = const EqualizerSettings();
    _changedLocally = false;
  }

  @visibleForTesting
  Future<void> reloadForTest() async {
    _changedLocally = false;
    await _load();
  }
}
