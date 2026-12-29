import 'dart:async';

import 'package:flutter/material.dart';

import '../services/tts_backend.dart';
import '../services/tts_service.dart';
import '../services/tts_settings.dart';
import '../utils/ui_tokens.dart';

/// 中文配音（TTS）设置页（F01）。
///
/// 对齐竞品页的分组骨架，但按 v1.16 的能力位渲染（F15）：
/// 配音方式单选组 / 后端状态行 + 操作 / 原声压低滑杆 / 高级音频处理占位 /
/// 配音语言占位。端侧模型项（Pokka Mini）只显示为不可用说明，不提供下载。
class TtsSettingsScreen extends StatefulWidget {
  const TtsSettingsScreen({super.key});

  @override
  State<TtsSettingsScreen> createState() => _TtsSettingsScreenState();
}

class _TtsSettingsScreenState extends State<TtsSettingsScreen> {
  final TtsSettingsStore _store = TtsSettingsStore.instance;
  final TtsService _service = TtsService.instance;
  late final TextEditingController _urlController = TextEditingController(
    text: _store.current.voiceBagUrl,
  );
  bool _urlDirty = false;
  bool _advancedOpen = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    _service.addListener(_onChanged);
    _service.applySettings(_store.current);
    unawaited(_store.ready.then((_) {
      if (!mounted) return;
      _service.applySettings(_store.current);
      if (!_urlDirty) _urlController.text = _store.current.voiceBagUrl;
    }));
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.removeListener(_onChanged);
    _service.removeListener(_onChanged);
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _applyUrl() async {
    final raw = _urlController.text;
    final normalized = VoiceBagBackend.normalizeBaseUrl(raw);
    if (normalized != raw) _urlController.text = normalized;
    _urlDirty = false;
    final before = _store.current.voiceBagUrl;
    await _store.setVoiceBagUrl(normalized);
    _service.applySettings(_store.current);
    if (normalized != before && _service.status != TtsBackendStatus.unknown) {
      await _service.probe();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _store.current;
    final theme = Theme.of(context);
    final caps = _service.backend.capabilities;
    return Scaffold(
      appBar: AppBar(title: const Text('中文配音（TTS）')),
      body: ListView(
        padding: const EdgeInsets.all(UiSpacing.large),
        children: [
          _SectionCard(
            title: '配音方式',
            children: [
              for (final kind in TtsBackendRegistry.kinds)
                _BackendTile(
                  kind: kind,
                  selected: settings.backendId == kind.id,
                  onTap: kind.enabled
                      ? () => _store
                            .setBackendId(kind.id)
                            .then((_) => _service.applySettings(_store.current))
                      : null,
                ),
              const SizedBox(height: UiSpacing.small),
              Text(
                '当前版本只提供 VoiceBag 本机 HTTP 后端。端侧 Pokka Mini 与 ZipVoice '
                '兜底位暂不随包提供，等后续评估后再开放。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SectionCard(
            title: '后端状态',
            children: [
              Row(
                children: [
                  Icon(
                    _statusIcon(_service.status),
                    size: 20,
                    color: _statusColor(_service.status, theme),
                  ),
                  const SizedBox(width: UiSpacing.small),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_service.statusLine),
                        if (_service.detail != null && _service.detail!.isNotEmpty)
                          Text(
                            _service.detail!,
                            style: theme.textTheme.bodySmall,
                          ),
                        if (_service.lastError != null)
                          Text(
                            _service.lastError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: UiSpacing.small),
              Wrap(
                spacing: UiSpacing.small,
                children: [
                  // F08：HTTP 路线下「校验/重新下载模型」换成「重新探测」。
                  TextButton.icon(
                    onPressed: _service.status == TtsBackendStatus.probing
                        ? null
                        : () => unawaited(_service.probe()),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重新探测'),
                  ),
                  // F09：HTTP 路线下「删除模型」换成「断开」（模型归 VoiceBag 管）。
                  TextButton.icon(
                    onPressed: _service.status == TtsBackendStatus.unknown
                        ? null
                        : _service.disconnect,
                    icon: const Icon(Icons.link_off, size: 18),
                    label: const Text('断开'),
                  ),
                ],
              ),
              const SizedBox(height: UiSpacing.small),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'VoiceBag 本机接口地址',
                  helperText: '默认 http://127.0.0.1:8765；改完点右侧应用',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => _urlDirty = true,
                onSubmitted: (_) => unawaited(_applyUrl()),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _urlDirty ? () => unawaited(_applyUrl()) : null,
                  child: const Text('应用地址'),
                ),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SectionCard(
            title: '原声压低程度：${settings.duckPercent}%',
            children: [
              Slider(
                value: settings.duckLevel,
                min: 0.0,
                max: 1.0,
                divisions: 20,
                label: '${settings.duckPercent}%',
                onChanged: (v) => unawaited(_store.setDuckLevel(v)),
              ),
              // F11 语义契约：只在配音真正出声时压低，其余时刻一律还原。
              Text(
                '0% 不压低；100% 配音播放期间原声静音；关闭配音或出错时恢复原声。'
                '合成等待期间不压低，配音出声才压低。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SectionCard(
            title: '高级音频处理（参考音）',
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '仅处理克隆音色所用的参考音，不影响合成朗读；'
                      '默认关闭降噪和首尾静音裁剪，保留中间自然停顿。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  IconButton(
                    tooltip: _advancedOpen ? '收起' : '展开',
                    onPressed: () => setState(() => _advancedOpen = !_advancedOpen),
                    icon: Icon(
                      _advancedOpen ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                ],
              ),
              if (_advancedOpen) ...[
                const SizedBox(height: UiSpacing.small),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('参考音降噪'),
                  subtitle: const Text('暂未开放：当前后端（VoiceBag）自行管理音色'),
                  value: false,
                  onChanged: null,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('首尾静音裁剪'),
                  subtitle: const Text('默认关闭；暂未开放'),
                  value: false,
                  onChanged: null,
                ),
                Text(
                  '技能位：referenceAudio=${caps.referenceAudio}，'
                  '该区块仅在后端声明参考音能力且提供参考音选择/试听时启用。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SectionCard(
            title: '配音语言（Pokka）',
            children: [
              // F14：仅 Pokka 端侧可见的语种选择；v1.16 固定自动中文。
              Row(
                children: [
                  const Expanded(child: Text('自动（推荐）')),
                  Text(
                    caps.languagePicker ? '' : '仅 Pokka 端侧可用，暂不提供',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          Text(
            '说明：配音总开关在播放页（字幕/循环按钮那一行）。文本源优先用该句译文，'
            '没有译文时用原文；纯中文句子由 TTS 直接朗读也可以，但不会额外翻译。'
            'VoiceBag 要求 Android 11+ 且正在运行并开启本机 API。',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  static IconData _statusIcon(TtsBackendStatus status) => switch (status) {
    TtsBackendStatus.ready => Icons.check_circle_outline,
    TtsBackendStatus.probing => Icons.hourglass_top,
    TtsBackendStatus.unreachable => Icons.error_outline,
    TtsBackendStatus.unknown => Icons.radio_button_unchecked,
  };

  static Color _statusColor(TtsBackendStatus status, ThemeData theme) =>
      switch (status) {
        TtsBackendStatus.ready => Colors.green,
        TtsBackendStatus.unreachable => theme.colorScheme.error,
        _ => theme.colorScheme.onSurfaceVariant,
      };
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.medium),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: UiSpacing.small),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _BackendTile extends StatelessWidget {
  const _BackendTile({
    required this.kind,
    required this.selected,
    required this.onTap,
  });

  final ({String id, String name, String note, bool enabled}) kind;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = !kind.enabled;
    final color = disabled
        ? theme.colorScheme.onSurface.withValues(alpha: 0.38)
        : theme.colorScheme.onSurface;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Radio<bool>(
              value: true,
              groupValue: selected,
              onChanged: onTap == null ? null : (_) => onTap!(),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    kind.name,
                    style: theme.textTheme.bodyLarge?.copyWith(color: color),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    kind.enabled ? kind.note : '${kind.note}（暂未启用）',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: disabled
                          ? theme.colorScheme.onSurface.withValues(alpha: 0.38)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
