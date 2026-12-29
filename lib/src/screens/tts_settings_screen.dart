import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../services/ref_audio_processor.dart';
import '../services/tts_backend.dart';
import '../services/tts_service.dart';
import '../services/tts_settings.dart';
import '../utils/ui_tokens.dart';

/// 中文配音（TTS）设置页（F01）。
///
/// 对齐竞品页的分组骨架，按后端能力位渲染（F15）：
/// 配音方式单选组（VoiceBag / ZipVoice 可用，Pokka Mini 仅说明）/
/// 后端状态行 + 操作 / 原声压低滑杆 / 高级音频处理（参考音降噪、首尾静音裁剪，
/// 默认关闭、保留中间停顿）/ 配音语言（ZipVoice 可用）。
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
  late final TextEditingController _zipUrlController = TextEditingController(
    text: _store.current.zipVoiceUrl,
  );
  late final TextEditingController _refPathController = TextEditingController(
    text: _store.current.refAudioPath,
  );
  late final TextEditingController _refTextController = TextEditingController(
    text: _store.current.refText,
  );
  bool _urlDirty = false;
  bool _zipUrlDirty = false;
  bool _advancedOpen = false;
  bool _refProcessing = false;
  String? _refResultText;
  String? _refErrorText;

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
      if (!_zipUrlDirty) _zipUrlController.text = _store.current.zipVoiceUrl;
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
    _zipUrlController.dispose();
    _refPathController.dispose();
    _refTextController.dispose();
    super.dispose();
  }

  Future<void> _applyZipUrl() async {
    final raw = _zipUrlController.text;
    final normalized = ZipVoiceBackend.normalizeBaseUrl(raw);
    if (normalized != raw) _zipUrlController.text = normalized;
    _zipUrlDirty = false;
    final before = _store.current.zipVoiceUrl;
    await _store.setZipVoiceUrl(normalized);
    _service.applySettings(_store.current);
    if (normalized != before && _service.status != TtsBackendStatus.unknown) {
      await _service.probe();
    }
  }

  /// F12 的「试听」前置：实际读文件并按 F13 开关预处理，回报时长变化与
  /// 可试听文件路径；任何失败都只在本区块报错，不影响朗读链路。
  Future<void> _processReference() async {
    setState(() {
      _refProcessing = true;
      _refResultText = null;
      _refErrorText = null;
    });
    try {
      final path = _refPathController.text.trim();
      if (path.isEmpty) {
        throw const FormatException('先填写参考音 WAV 文件的绝对路径');
      }
      final file = File(path);
      if (!await file.exists()) {
        throw FormatException('文件不存在：$path');
      }
      if (await file.length() > 64 * 1024 * 1024) {
        throw const FormatException('参考音文件过大（上限 64MB）');
      }
      final s = _store.current;
      final result = RefAudioProcessor.process(
        await file.readAsBytes(),
        denoise: s.refDenoise,
        trimSilence: s.refTrimSilence,
      );
      final outFile = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}rlplayer_ref_preview.wav',
      );
      await outFile.writeAsBytes(result.wav, flush: true);
      if (!mounted) return;
      setState(() {
        _refResultText =
            '已处理：${result.durationMsBefore} ms → ${result.durationMsAfter} ms'
            '（降噪 ${result.denoised ? "开" : "关"}，首尾裁剪 '
            '${result.trimmed ? "开" : "关"}，中间停顿保留）\n'
            '试听文件：${outFile.path}';
      });
    } on FormatException catch (e) {
      if (mounted) setState(() => _refErrorText = e.message);
    } on FileSystemException catch (e) {
      if (mounted) setState(() => _refErrorText = '读写出错：${e.message}');
    } finally {
      if (mounted) setState(() => _refProcessing = false);
    }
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
                'VoiceBag 与 ZipVoice 均为本机/自建 HTTP 后端：本应用不打包模型。'
                'Pokka Mini 端侧需要端侧推理引擎与约 145MB 模型资产，暂随包不提供；'
                '选它只会看到说明，不会下载任何东西。',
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
              if (settings.backendId == TtsBackendRegistry.zipvoice) ...[
                TextField(
                  controller: _zipUrlController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'ZipVoice 服务地址',
                    helperText: '默认 http://127.0.0.1:8766；改完点右侧应用',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => _zipUrlDirty = true,
                  onSubmitted: (_) => unawaited(_applyZipUrl()),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _zipUrlDirty ? () => unawaited(_applyZipUrl()) : null,
                    child: const Text('应用地址'),
                  ),
                ),
              ] else ...[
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
                if (!caps.referenceText)
                  Text(
                    '当前后端（VoiceBag）自行管理音色：不需要本应用提供参考音，'
                    '降噪与首尾裁剪也由它处理。切到 ZipVoice 后可在这里设置。',
                    style: theme.textTheme.bodySmall,
                  )
                else ...[
                  TextField(
                    controller: _refPathController,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: '参考音文件（WAV PCM16 绝对路径）',
                      helperText: '只支持 16-bit PCM WAV，单声道/立体声；不读取其他格式',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => unawaited(_store.setRefAudioPath(v)),
                  ),
                  const SizedBox(height: UiSpacing.small),
                  TextField(
                    controller: _refTextController,
                    maxLines: 2,
                    minLines: 1,
                    decoration: const InputDecoration(
                      labelText: '参考文本（与参考音逐字一致）',
                      helperText: 'ZipVoice 硬前提：文字与录音内容不一致会合成出错',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => unawaited(_store.setRefText(v)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('参考音降噪'),
                    subtitle: const Text('默认关闭；谱减降噪，只作用于参考音'),
                    value: settings.refDenoise,
                    onChanged: (v) => unawaited(_store.setRefDenoise(v)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('首尾静音裁剪'),
                    subtitle: const Text('默认关闭；只裁首尾，中间停顿保留'),
                    value: settings.refTrimSilence,
                    onChanged: (v) => unawaited(_store.setRefTrimSilence(v)),
                  ),
                  Row(
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _refProcessing
                            ? null
                            : () => unawaited(_processReference()),
                        icon: const Icon(Icons.graphic_eq, size: 18),
                        label: Text(_refProcessing ? '处理中…' : '处理并生成试听文件'),
                      ),
                    ],
                  ),
                  if (_refResultText != null)
                    Padding(
                      padding: const EdgeInsets.only(top: UiSpacing.small),
                      child: Text(
                        _refResultText!,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  if (_refErrorText != null)
                    Padding(
                      padding: const EdgeInsets.only(top: UiSpacing.small),
                      child: Text(
                        _refErrorText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                ],
                const SizedBox(height: UiSpacing.small),
                Text(
                  '仅处理克隆音色所用的参考音，不影响合成朗读；'
                  '中间自然停顿保留。能力位：referenceAudio=${caps.referenceAudio}，'
                  'referenceText=${caps.referenceText}。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SectionCard(
            title: caps.languagePicker ? '配音语言' : '配音语言（仅支持语种选择的后端）',
            children: [
              if (caps.languagePicker)
                DropdownButtonFormField<String>(
                  initialValue: settings.language,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final l in TtsSettings.languages)
                      DropdownMenuItem(value: l.code, child: Text(l.label)),
                  ],
                  onChanged: (v) {
                    if (v != null) unawaited(_store.setLanguage(v));
                  },
                )
              else
                Row(
                  children: [
                    const Expanded(child: Text('自动（推荐）')),
                    Text(
                      '当前后端不支持语种选择',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              const SizedBox(height: UiSpacing.small),
              Text(
                caps.languagePicker
                    ? '语种随合成请求一起发给后端；「自动」由后端自行判断。'
                    : 'VoiceBag 的音色与语种由它自己管理；Pokka 端侧暂不随包提供。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          Text(
            '说明：配音总开关在播放页（字幕/循环按钮那一行）。文本源优先用该句译文，'
            '没有译文时用原文；纯中文句子由 TTS 直接朗读也可以，但不会额外翻译。'
            'VoiceBag 要求 Android 11+ 且正在运行并开启本机 API；ZipVoice 需要自建 '
            'HTTP 服务并按约定提供 /health 与 /tts 接口。',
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
