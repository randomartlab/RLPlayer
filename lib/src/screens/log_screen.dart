import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';
import '../utils/ui_tokens.dart';

/// 应用内日志页（T-H04）：级别色标、关键字搜索、复制/导出/清空。
///
/// 用途：用户报障时不连 adb 就能取到现场证据（哪个接口回了什么状态码、
/// 音源加载失败、登录态被清除的原因）。
class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  final TextEditingController _search = TextEditingController();
  LogLevel? _minLevel;
  StreamSubscription<LogEntry>? _sub;

  @override
  void initState() {
    super.initState();
    // 实时刷新：新日志进来立刻可见。
    _sub = AppLog.instance.onEntry.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _search.dispose();
    super.dispose();
  }

  static Color _levelColor(LogLevel level, ColorScheme scheme) =>
      switch (level) {
        LogLevel.debug => scheme.onSurfaceVariant,
        LogLevel.info => scheme.primary,
        LogLevel.warn => Colors.orange.shade800,
        LogLevel.error => scheme.error,
      };

  Future<void> _copyAll(List<LogEntry> entries) async {
    final text = entries.map((e) => e.line).join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制 ${entries.length} 行日志'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final all = AppLog.instance.query(
      keyword: _search.text,
      minLevel: _minLevel,
    );
    final reversed = all.reversed.toList();

    return Scaffold(
      appBar: AppBar(
        title: Text('应用内日志（${all.length}/${AppLog.instance.entries.length}）'),
        actions: [
          IconButton(
            tooltip: '复制完整诊断',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: AppLog.instance.exportDiagnostics()),
              );
              if (context.mounted)
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制完整诊断（含设备、堆栈，凭据已隐藏）')),
                );
            },
          ),
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all),
            onPressed: all.isEmpty ? null : () => _copyAll(all),
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () {
              AppLog.instance.clear();
              setState(() {});
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.medium),
            child: TextField(
              controller: _search,
              decoration: const InputDecoration(
                hintText: '关键字（如 Auth、401、timeout）',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: UiSpacing.medium),
            child: Row(
              children: [
                for (final entry in {
                  null: '全部',
                  LogLevel.info: 'info+',
                  LogLevel.warn: 'warn+',
                  LogLevel.error: 'error',
                }.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: UiSpacing.small),
                    child: ChoiceChip(
                      label: Text(entry.value),
                      selected: _minLevel == entry.key,
                      onSelected: (_) => setState(() => _minLevel = entry.key),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: reversed.isEmpty
                ? Center(
                    child: Text(
                      '暂无日志',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  )
                : ListView.builder(
                    itemCount: reversed.length,
                    itemBuilder: (context, index) {
                      final entry = reversed[index];
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: UiSpacing.medium,
                          vertical: 2,
                        ),
                        child: SelectableText(
                          entry.line,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.35,
                            fontFamily: 'monospace',
                            color: _levelColor(entry.level, scheme),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
