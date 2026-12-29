import 'package:flutter/material.dart';

import '../services/audio_motion_controller.dart';
import '../services/motion_director.dart';

/// 设置 → 外观里的「封面随音乐律动」：开关、9 套预设、灵敏度、强度。
///
/// 不需要录音权限：信号来自本播放器自己解码送声卡的 PCM 副本。
class AudioMotionSection extends StatelessWidget {
  const AudioMotionSection({super.key});

  @override
  Widget build(BuildContext context) {
    final motion = AudioMotionController.instance;
    return ListenableBuilder(
      listenable: motion,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final on = motion.enabled && motion.supported;
        final notice = motion.notice;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('audio_motion_switch'),
              secondary: Icon(
                Icons.graphic_eq,
                color: on ? scheme.primary : null,
              ),
              title: const Text('封面随音乐律动'),
              value: on,
              onChanged: motion.supported
                  ? (value) {
                      motion.setEnabled(value);
                    }
                  : null,
              subtitle: Text(
                !motion.supported
                    ? '仅 Android 支持；其他平台保留歌词轻颤'
                    : on
                        ? (notice ??
                            '按真实解码的鼓点和响度触发画面；只读本播放器的音频输出，不需要麦克风权限')
                        : '关闭时封面只在换歌词时轻颤',
              ),
            ),
            if (motion.supported && motion.enabled) ...[
              if (notice != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Text(
                    notice,
                    key: const ValueKey('audio_motion_notice'),
                    style: TextStyle(color: scheme.error, fontSize: 12),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('律动预设', style: Theme.of(context).textTheme.titleSmall),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in kMotionPresets)
                      ChoiceChip(
                        key: ValueKey('motion_preset_${preset.id}'),
                        label: Text(preset.name),
                        selected: motion.presetId == preset.id,
                        onSelected: (_) => motion.setPreset(preset.id),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(
                  motion.preset.description,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              _MotionSlider(
                sliderKey: const ValueKey('audio_motion_sensitivity'),
                title: '灵敏度',
                valueLabel: '响度门槛 ${_gateLabel(motion)}',
                value: motion.sensitivity.toDouble(),
                min: 0,
                max: 100,
                onChanged: (v) => motion.setSensitivity(v.round()),
                hint: '往右门槛越低，轻的鼓点也会触发；安静处始终不动',
              ),
              _MotionSlider(
                sliderKey: const ValueKey('audio_motion_strength'),
                title: '律动强度',
                valueLabel: '${motion.strengthPercent}%',
                value: motion.strengthPercent.toDouble(),
                min: 30,
                max: 130,
                onChanged: (v) => motion.setStrengthPercent(v.round()),
                hint: '整体放大所有动作的幅度，不改变触发时机',
              ),
            ],
          ],
        );
      },
    );
  }

  static String _gateLabel(AudioMotionController motion) {
    final gate = -22.0 + (-45.0 + 22.0) * (motion.sensitivity.clamp(0, 100) / 100.0);
    return '${gate.toStringAsFixed(1)} dBFS';
  }
}

class _MotionSlider extends StatelessWidget {
  const _MotionSlider({
    required this.sliderKey,
    required this.title,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.hint,
  });

  final Key sliderKey;
  final String title;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(title, style: Theme.of(context).textTheme.bodyMedium),
              const Spacer(),
              Text(valueLabel, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
          Slider(
            key: sliderKey,
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: (max - min).round(),
            onChanged: onChanged,
          ),
          Text(hint, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}
