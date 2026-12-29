import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/player_lyric_settings.dart';
import '../utils/ui_tokens.dart';

/// 字幕样式分档设置（T-B03）：迷你条 / 封面下 / 全屏三档。
///
/// 每档只给"能改且不互相顶坏"的项：字号 + 行高，全屏另给一个基准字号。
/// 非活跃行字号**不单独给滑杆**（它恒等于活跃 −2sp）：两档分别调会出现
/// 非活跃比活跃还大，活动行强调就没了。
Future<void> showLyricStyleSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const LyricStyleSheet(),
  );
}

class LyricStyleSheet extends StatelessWidget {
  const LyricStyleSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<PlayerLyricSettingsProvider>();
    final s = settings.settings;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          UiSpacing.large,
          0,
          UiSpacing.large,
          UiSpacing.large,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '字幕样式分档',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton(
                  onPressed: settings.resetToDefaults,
                  child: const Text('恢复默认'),
                ),
              ],
            ),
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              '三个位置密度不同，各调各的；字号与「歌词字体大小」的倍率相乘。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: UiSpacing.large),
            _Section(context, '迷你播放条'),
            _SliderRow(
              label: '字号',
              value: s.miniFontSize,
              range: LyricStyleRange.miniFont,
              onChanged: settings.setMiniFontSize,
            ),
            _SliderRow(
              label: '行高',
              value: s.miniLineHeight,
              range: LyricStyleRange.miniLineHeight,
              divisions: 9,
              format: (v) => v.toStringAsFixed(1),
              onChanged: settings.setMiniLineHeight,
            ),
            _Preview(s.miniFontSize, s.miniLineHeight, compact: true),
            const Divider(height: UiSpacing.xLarge),
            _Section(context, '封面下方当前行'),
            _SliderRow(
              label: '字号',
              value: s.smallFontSize,
              range: LyricStyleRange.smallFont,
              onChanged: settings.setSmallFontSize,
            ),
            _SliderRow(
              label: '行高',
              value: s.smallLineHeight,
              range: LyricStyleRange.smallLineHeight,
              divisions: 11,
              format: (v) => v.toStringAsFixed(1),
              onChanged: settings.setSmallLineHeight,
            ),
            _Preview(s.smallFontSize, s.smallLineHeight),
            const Divider(height: UiSpacing.xLarge),
            _Section(context, '全屏歌词'),
            _SliderRow(
              label: '当前行字号（非当前行自动 −2）',
              value: s.fullActiveFontSize,
              range: LyricStyleRange.fullFont,
              onChanged: settings.setFullActiveFontSize,
              trailing: ' 非当前 ${s.fullInactiveFontSize.toStringAsFixed(0)}',
            ),
            _SliderRow(
              label: '行高',
              value: s.fullLineHeight,
              range: LyricStyleRange.fullLineHeight,
              divisions: 12,
              format: (v) => v.toStringAsFixed(1),
              onChanged: settings.setFullLineHeight,
            ),
            _Preview(s.fullActiveFontSize, s.fullLineHeight),
          ],
        ),
      ),
    );
  }

  Widget _Section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(bottom: UiSpacing.xSmall),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    ),
  );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.range,
    required this.onChanged,
    this.divisions = 20,
    this.format,
    this.trailing = '',
  });

  final String label;
  final double value;
  final LyricStyleRange range;
  final void Function(double) onChanged;
  final int divisions;
  final String Function(double)? format;
  final String trailing;

  @override
  Widget build(BuildContext context) {
    final shown = format == null ? value.toStringAsFixed(0) : format!(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.bodySmall),
            ),
            Text(
              '$shown$trailing',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        Slider(
          value: value.clamp(range.min, range.max),
          min: range.min,
          max: range.max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

/// 用当前设置渲染一行，调的时候立刻看到效果。
class _Preview extends StatelessWidget {
  const _Preview(this.fontSize, this.lineHeight, {this.compact = false});

  final double fontSize;
  final double lineHeight;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: UiSpacing.medium),
      child: Text(
        compact ? '示例字幕一行' : '示例字幕：今夜的风声很像你的呼吸',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          // 倍率不进预览：设置页本身的字号由系统/全局缩放决定，这里只反映
          // 该档基准值，否则用户拖滑杆看到的会是两个变量的乘积、无从判断。
          fontSize: fontSize,
          height: lineHeight,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
