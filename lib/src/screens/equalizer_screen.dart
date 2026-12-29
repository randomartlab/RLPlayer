import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/equalizer.dart';

/// 均衡器设置页（v1.17）：开关、出厂/自定义预设、十段手动调节与保存。
///
/// Android 落到系统 Equalizer；其他平台（含 macOS）保存设置但不生效。
class EqualizerScreen extends StatefulWidget {
  const EqualizerScreen({super.key});

  @override
  State<EqualizerScreen> createState() => _EqualizerScreenState();
}

class _EqualizerScreenState extends State<EqualizerScreen> {
  final EqualizerStore _store = EqualizerStore.instance;
  late List<double> _draft;
  String? _editingId;

  bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _syncDraft();
    _store.addListener(_onStore);
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(_syncDraft);
  }

  void _syncDraft() {
    final active = _store.current.activePreset;
    _draft = [...active.gains];
    _editingId = _store.current.presetId;
  }

  Future<void> _saveAsPreset() async {
    final controller = TextEditingController(
      text: _store.current.activePreset.builtIn ? '' : _store.current.activePreset.name,
    );
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存为自定义预设'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: kEqualizerMaxNameLength,
          decoration: const InputDecoration(hintText: '预设名称（最多 24 字）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    final current = _store.current.activePreset;
    final saved = await _store.saveCustom(
      id: current.builtIn ? null : current.id,
      name: name,
      gains: _draft,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(saved == null ? '自定义预设已达 30 条上限' : '已保存预设「${saved.name}」'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _deletePreset(EqualizerPreset preset) async {
    final ok = await _store.deleteCustom(preset.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? '已删除预设「${preset.name}」' : '删除失败'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = _store.current;
    final active = settings.activePreset;
    return Scaffold(
      appBar: AppBar(title: const Text('均衡器')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (!_supported)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '当前设备（桌面/非 Android）没有系统均衡器，设置会保存但不会改变声音。',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
          SwitchListTile(
            title: const Text('启用均衡器'),
            subtitle: const Text('关闭时旁路，不改动任何频段'),
            value: settings.enabled,
            onChanged: (v) => _store.setEnabled(v),
          ),
          const SizedBox(height: 8),
          Text('预设', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in settings.allPresets)
                ChoiceChip(
                  label: Text(p.name),
                  selected: p.id == settings.presetId,
                  onSelected: (_) => _store.selectPreset(p.id),
                ),
            ],
          ),
          if (!active.builtIn)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _deletePreset(active),
                icon: const Icon(Icons.delete_outline),
                label: const Text('删除这个自定义预设'),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '当前：${active.name}（拖动频段滑杆可手动微调）',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              TextButton.icon(
                onPressed: _saveAsPreset,
                icon: const Icon(Icons.save_outlined),
                label: const Text('保存为预设'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < kEqualizerFrequencies.length; i++)
            _BandSlider(
              label: _fmtFrequency(kEqualizerFrequencies[i]),
              value: _draft[i],
              onChanged: (v) => setState(() => _draft[i] = v),
            ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => setState(() => _draft = List.filled(10, 0.0)),
            child: const Text('全部归零（直通曲线）'),
          ),
          Text(
            '自定义预设最多 30 条、名称最多 24 字；出厂预设 4 条（直通 / 贴耳温润 / 深度助眠 / 清晰人声）。'
            '修改频段后点「保存为预设」才会落盘；选中的预设立即生效。',
            style: theme.textTheme.bodySmall,
          ),
          if (_editingId != null) const SizedBox.shrink(),
        ],
      ),
    );
  }

  static String _fmtFrequency(double hz) {
    if (hz >= 1000) {
      final k = hz / 1000;
      return k == k.roundToDouble()
          ? '${k.round()} kHz'
          : '${k.toStringAsFixed(1)} kHz';
    }
    return '${hz.round()} Hz';
  }
}

class _BandSlider extends StatelessWidget {
  const _BandSlider({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 64, child: Text(label, style: const TextStyle(fontSize: 12))),
        Expanded(
          child: Slider(
            min: kEqualizerMinDb,
            max: kEqualizerMaxDb,
            divisions: 48,
            value: value.clamp(kEqualizerMinDb, kEqualizerMaxDb).toDouble(),
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(
            '${value >= 0 ? '+' : ''}${value.toStringAsFixed(1)} dB',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }
}
