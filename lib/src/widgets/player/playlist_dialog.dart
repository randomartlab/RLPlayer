import 'dart:async';

import 'package:flutter/material.dart';
import '../../services/privacy_mode.dart';
import 'package:provider/provider.dart';

import '../../providers/audio_provider.dart';
import '../../utils/ui_tokens.dart';

/// 播放队列弹窗（PRD §5.6.5 / UI 规范 §4.6）。
///
/// - 圆角 18dp，最大高度 70% 屏高；
/// - ReorderableListView 长按拖拽排序；
/// - 左滑删除；
/// - 当前播放行高亮（primary 色 + 音符图标）；
/// - 点击行跳播。
Future<void> showPlaylistDialog(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.7,
    ),
    builder: (context) => const _PlaylistSheet(),
  );
}

class _PlaylistSheet extends StatelessWidget {
  const _PlaylistSheet();

  @override
  Widget build(BuildContext context) {
    final audio = context.watch<AudioPlayerProvider>();
    final scheme = Theme.of(context).colorScheme;
    final queue = audio.queue;
    final currentId = audio.currentTrack?.id;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.all(UiSpacing.medium),
          child: Row(
            children: [
              Icon(Icons.queue_music, color: scheme.primary),
              const SizedBox(width: UiSpacing.small),
              Expanded(
                child: Text(
                  '播放队列（${queue.length}）',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (queue.isEmpty)
          const Padding(
            padding: EdgeInsets.all(UiSpacing.xLarge),
            child: Text('队列为空'),
          )
        else
          Flexible(
            child: ReorderableListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: UiSpacing.large),
              itemCount: queue.length,
              onReorderItem: (oldIndex, newIndex) =>
                  audio.reorderQueue(oldIndex, newIndex),
              itemBuilder: (context, index) {
                final track = queue[index];
                final isCurrent = track.id == currentId;
                return Dismissible(
                  key: Key('queue_${track.id}_$index'),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    color: scheme.errorContainer,
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: UiSpacing.large),
                    child: Icon(
                      Icons.delete_outline,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  onDismissed: (_) => audio.removeFromQueue(index),
                  child: ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.medium,
                    ),
                    leading: isCurrent
                        ? Icon(Icons.music_note, color: scheme.primary)
                        : Text(
                            '$index',
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                    title: Text(
                      context
                              .watch<PrivacyModeStore>()
                              .current
                              .titleOverride() ??
                          track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        color: isCurrent ? scheme.primary : null,
                        fontWeight: isCurrent
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    subtitle:
                        track.artist != null &&
                            !context
                                .watch<PrivacyModeStore>()
                                .current
                                .hidesArtist
                        ? Text(
                            track.artist!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          )
                        : null,
                    trailing: ReorderableDragStartListener(
                      index: index,
                      child: Icon(
                        Icons.drag_handle,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: isCurrent ? null : () => audio.jumpTo(index),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// 倍速滑杆弹窗（PRD §5.6.3：0.25–2.5 步进 0.25，生效值钳制 0.5–2.0）。
Future<void> showSpeedSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => const _SpeedSheet(),
  );
}

class _SpeedSheet extends StatefulWidget {
  const _SpeedSheet();

  @override
  State<_SpeedSheet> createState() => _SpeedSheetState();
}

class _SpeedSheetState extends State<_SpeedSheet> {
  double _value = 1.0;

  @override
  void initState() {
    super.initState();
    _value = context.read<AudioPlayerProvider>().speed;
  }

  @override
  Widget build(BuildContext context) {
    final audio = context.read<AudioPlayerProvider>();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpacing.xLarge,
        0,
        UiSpacing.xLarge,
        UiSpacing.xLarge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '播放速度',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: UiSpacing.small),
          Row(
            children: [
              const Text('0.5×'),
              Expanded(
                child: Slider(
                  value: _value.clamp(0.5, 2.5),
                  min: 0.5,
                  max: 2.5,
                  divisions: 8,
                  label: '${_value.toStringAsFixed(2)}×',
                  activeColor: scheme.primary,
                  onChanged: (value) =>
                      setState(() => _value = (value * 4).round() / 4),
                  onChangeEnd: (value) => audio.setSpeed(value),
                ),
              ),
              const Text('2.5×'),
            ],
          ),
          const SizedBox(height: UiSpacing.small),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () {
                setState(() => _value = 1.0);
                audio.setSpeed(1.0);
              },
              child: const Text('恢复 1.0×'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 睡眠定时弹窗（PRD §5.6.6：预设时长 / 指定时刻 / 取消）。
Future<void> showSleepTimerSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => const _SleepTimerSheet(),
  );
}

class _SleepTimerSheet extends StatelessWidget {
  const _SleepTimerSheet();

  static const _presets = [
    (5, '5 分钟'),
    (10, '10 分钟'),
    (15, '15 分钟'),
    (30, '30 分钟'),
    (60, '1 小时'),
    (120, '2 小时'),
  ];

  @override
  Widget build(BuildContext context) {
    final audio = context.watch<AudioPlayerProvider>();
    final scheme = Theme.of(context).colorScheme;
    final sleepAt = audio.sleepAt;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpacing.xLarge,
        0,
        UiSpacing.xLarge,
        UiSpacing.xLarge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '睡眠定时',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
          if (audio.sleepAfterCurrentTrack)
            _SleepActiveBanner(
              icon: Icons.playlist_play,
              children: const [
                Text('将在播完当前曲后停止', style: TextStyle(fontSize: 13)),
              ],
              onCancel: audio.cancelSleepTimer,
            ),
          if (sleepAt != null)
            _SleepActiveBanner(
              icon: Icons.bedtime,
              children: [
                Flexible(
                  child: Text(
                    '已设置 ${_hhmm(sleepAt)} 停止播放',
                    style: const TextStyle(fontSize: 13),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Text(' · ', style: TextStyle(fontSize: 13)),
                _SleepCountdown(audio: audio),
              ],
              actions: [
                // +5/+10 在定时没在跑时是无效的（没有基准可延长），
                // 所以直接禁用而不是悄悄新起一个定时。
                TextButton(
                  onPressed: () => _extend(context, audio, 5),
                  child: const Text('+5 分'),
                ),
                TextButton(
                  onPressed: () => _extend(context, audio, 10),
                  child: const Text('+10 分'),
                ),
                TextButton(
                  onPressed: audio.cancelSleepTimer,
                  child: const Text('取消'),
                ),
              ],
            ),
          const SizedBox(height: UiSpacing.medium),
          Text(
            '按时长',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: UiSpacing.xSmall),
          Wrap(
            spacing: UiSpacing.small,
            runSpacing: UiSpacing.small,
            children: [
              // 「播完当前曲」放最前：ASMR 单册数小时，"我不想设闹钟，
              // 听完这册就停"比"30 分钟后停"更常用。
              ActionChip(
                avatar: const Icon(Icons.playlist_play, size: 16),
                label: const Text('播完当前曲'),
                onPressed: () {
                  audio.setSleepAfterCurrentTrack();
                  Navigator.of(context).pop();
                },
              ),
              for (final (minutes, label) in _presets)
                ActionChip(
                  label: Text(label),
                  onPressed: () {
                    audio.setSleepTimerMinutes(minutes);
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          Text(
            '指定时刻',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: UiSpacing.xSmall),
          OutlinedButton.icon(
            icon: const Icon(Icons.schedule),
            label: const Text('选择时间（24 小时制）'),
            onPressed: () async {
              final now = TimeOfDay.now();
              final picked = await showTimePicker(
                context: context,
                initialTime: now,
              );
              if (picked == null) return;
              audio.setSleepTimerAt(picked.hour, picked.minute);
              if (context.mounted) Navigator.of(context).pop();
            },
          ),
        ],
      ),
    );
  }
}

/// 24 小时制 `HH:mm`。
String _hhmm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// 剩余时长：`42 分`／`1 时 08 分`（大字体下不撑破横幅）。
String _remainingLabel(Duration left) {
  if (left.inSeconds <= 0) return '即将停止';
  final hours = left.inHours;
  if (hours == 0) {
    final minutes = left.inMinutes;
    return minutes == 0 ? '${left.inSeconds} 秒' : '$minutes 分';
  }
  return '$hours 时 ${left.inMinutes % 60} 分';
}

void _extend(BuildContext context, AudioPlayerProvider audio, int minutes) {
  if (!audio.extendSleepTimer(minutes)) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('定时已延长 $minutes 分钟'),
        duration: const Duration(seconds: 2),
      ),
    );
}

/// 定时生效中的横幅（图标 + 文案 + 可选按钮组）。
class _SleepActiveBanner extends StatelessWidget {
  const _SleepActiveBanner({
    required this.icon,
    required this.children,
    this.actions = const [],
    this.onCancel,
  });

  final IconData icon;
  final List<Widget> children;
  final List<Widget> actions;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: UiSpacing.small),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.medium,
          vertical: UiSpacing.small,
        ),
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(UiRadii.control),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: scheme.onPrimaryContainer),
                const SizedBox(width: UiSpacing.small),
                ...children,
                if (actions.isEmpty && onCancel != null)
                  Expanded(
                    child: TextButton(
                      onPressed: onCancel,
                      child: const Text('取消'),
                    ),
                  ),
              ],
            ),
            if (actions.isNotEmpty)
              Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
          ],
        ),
      ),
    );
  }
}

/// 剩余时间倒计时（每秒刷一次；只重建这一小块，不重建整个 Sheet）。
class _SleepCountdown extends StatefulWidget {
  const _SleepCountdown({required this.audio});

  final AudioPlayerProvider audio;

  @override
  State<_SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<_SleepCountdown> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.audio.sleepRemaining;
    if (left == null) return const SizedBox.shrink();
    return Text(
      '剩 ${_remainingLabel(left)}',
      style: const TextStyle(fontSize: 13),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
