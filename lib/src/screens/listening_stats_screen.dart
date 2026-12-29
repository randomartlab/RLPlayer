import 'package:flutter/material.dart';

import '../services/listening_stats.dart';

/// 本地收听统计页（v1.17）：总时长 / 今日 / 作品数 / 连续天数 + 7×24 热力图。
/// 数据只在本机，不上传。
class ListeningStatsScreen extends StatelessWidget {
  const ListeningStatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = ListeningStatsStore.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('收听统计')),
      body: AnimatedBuilder(
        animation: store,
        builder: (context, _) {
          final data = store.data;
          final now = DateTime.now();
          final todayMs = data.dailyMs[ListeningStatsData.dateKey(now)] ?? 0;
          final heat = data.weekdayHourHeat();
          final maxVal = heat
              .expand((row) => row)
              .fold<int>(0, (a, b) => a > b ? a : b);
          final theme = Theme.of(context);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  _StatCard(label: '累计收听', value: _fmtDuration(data.totalMs())),
                  _StatCard(label: '今日', value: _fmtDuration(todayMs)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _StatCard(label: '听过的作品', value: '${data.trackIds.length}'),
                  _StatCard(label: '连续天数', value: '${data.streakDays(now)} 天'),
                ],
              ),
              const SizedBox(height: 20),
              Text('一周 × 24 小时热力图', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(
                '颜色越深，这个时段听得越多（只统计本机播放时长）。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              _Heatmap(heat: heat, maxValue: maxVal),
              const SizedBox(height: 16),
              if (data.totalMs() == 0)
                Text(
                  '还没有收听记录。播放音频后，这里会按小时累计。',
                  style: theme.textTheme.bodySmall,
                ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: data.totalMs() == 0
                    ? null
                    : () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('清空收听统计？'),
                            content: const Text('只清空本机统计，不影响播放历史、收藏和下载。'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(ctx).pop(false),
                                child: const Text('取消'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.of(ctx).pop(true),
                                child: const Text('清空'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) await store.clear();
                      },
                icon: const Icon(Icons.delete_outline),
                label: const Text('清空统计'),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _fmtDuration(int ms) {
    if (ms <= 0) return '0 分钟';
    final minutes = ms ~/ 60000;
    if (minutes < 60) return '$minutes 分钟';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '$h 小时' : '$h 小时 $m 分';
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: theme.textTheme.bodySmall),
              const SizedBox(height: 4),
              Text(value, style: theme.textTheme.titleMedium),
            ],
          ),
        ),
      ),
    );
  }
}

class _Heatmap extends StatelessWidget {
  const _Heatmap({required this.heat, required this.maxValue});
  final List<List<int>> heat;
  final int maxValue;

  static const _days = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SizedBox(width: 22),
            for (var h = 0; h < 24; h++)
              Expanded(
                child: Center(
                  child: Text(
                    h % 6 == 0 ? '$h' : '',
                    style: const TextStyle(fontSize: 9),
                  ),
                ),
              ),
          ],
        ),
        for (var d = 0; d < 7; d++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Text(_days[d], style: const TextStyle(fontSize: 11)),
                ),
                for (var h = 0; h < 24; h++)
                  Expanded(
                    child: Container(
                      height: 16,
                      margin: const EdgeInsets.all(1),
                      decoration: BoxDecoration(
                        color: _colorFor(heat[d][h], scheme),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Color _colorFor(int value, ColorScheme scheme) {
    if (value <= 0 || maxValue <= 0) {
      return scheme.surfaceContainerHighest.withValues(alpha: 0.45);
    }
    final t = (value / maxValue).clamp(0.0, 1.0);
    return scheme.primary.withValues(alpha: 0.15 + 0.85 * t);
  }
}
