import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/privacy_mode.dart';
import '../utils/ui_tokens.dart';

/// 防社死设置页（T-H02 总开关 + 子项）。
///
/// 独立页而不是设置页里的一堆开关：这里有"自定义标题"输入框，
/// 嵌进偏好卡片会让那张卡片变成半屏高的表单。
class PrivacyModeSettingsScreen extends StatelessWidget {
  const PrivacyModeSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PrivacyModeStore>();
    final settings = store.current;
    return Scaffold(
      appBar: AppBar(title: const Text('防社死模式')),
      body: ListView(
        padding: const EdgeInsets.all(UiSpacing.large),
        children: [
          Text(
            '开启后按下方选项保护通知栏、锁屏、播放器和浏览封面。关闭后恢复原始显示。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: UiSpacing.large),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('防社死模式'),
            subtitle: const Text('总开关'),
            value: settings.enabled,
            onChanged: store.setEnabled,
          ),
          const Divider(height: UiSpacing.xLarge),
          // SwitchListTile 没有 enabled 参数，禁用只能靠 onChanged: null。
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('模糊封面'),
            subtitle: Text(
              settings.enabled ? '浏览页、详情、播放器和通知栏全部生效' : '开启总开关后生效',
            ),
            value: settings.blurCover,
            onChanged: settings.enabled ? store.setBlurCover : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('替换标题'),
            subtitle: const Text('通知栏、锁屏和播放条隐藏曲目与作品名'),
            value: settings.maskTitle,
            onChanged: settings.enabled ? store.setMaskTitle : null,
          ),
          const SizedBox(height: UiSpacing.medium),
          _TitleField(store: store, settings: settings),
          const SizedBox(height: UiSpacing.medium),
          _DisguiseField(
            label: '伪装艺术家',
            helper: '留空则隐去艺术家；锁屏、通知栏同步生效',
            value: settings.customArtist,
            enabled: settings.enabled && settings.maskTitle,
            onSubmitted: (v) => store.setCustomArtist(v.trim()),
          ),
          _DisguiseField(
            label: '伪装专辑',
            helper: '留空则不显示专辑',
            value: settings.customAlbum,
            enabled: settings.enabled && settings.maskTitle,
            onSubmitted: (v) => store.setCustomAlbum(v.trim()),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: settings.enabled && settings.maskTitle
                  ? store.resetDisguise
                  : null,
              child: const Text('一键恢复默认伪装'),
            ),
          ),
          const SizedBox(height: UiSpacing.medium),
          Text(
            '说明：网络封面只在已下载到本地时才做模糊（边下载边糊会有"清晰封面闪一下"的'
            '窗口，那是漏洞不是性能问题）；没本地图时通知栏直接不显示封面。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _TitleField extends StatefulWidget {
  const _TitleField({required this.store, required this.settings});

  final PrivacyModeStore store;
  final PrivacyModeSettings settings;

  @override
  State<_TitleField> createState() => _TitleFieldState();
}

class _TitleFieldState extends State<_TitleField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.settings.customTitle,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _controller,
          // 不实时写盘：这是一段要打完的话，边打字边存会把"默认显示字幕"
          // 之类其它偏好的 load 竞态一并搅乱。失焦/确认时提交。
          onSubmitted: (value) => widget.store.setCustomTitle(value),
          enabled: widget.settings.enabled && widget.settings.maskTitle,
          decoration: InputDecoration(
            labelText: '替换成什么标题',
            helperText: '留空则用「${PrivacyModeSettings.defaultTitle}」',
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: UiSpacing.small),
        Row(
          children: [
            TextButton(
              onPressed: () {
                _controller.text = '';
                widget.store.resetTitle();
              },
              child: const Text('恢复默认标题'),
            ),
            // 光有按钮不点不生效：用户改完字要能立刻看到通知栏跟着变。
            TextButton(
              onPressed: () => widget.store.setCustomTitle(_controller.text),
              child: const Text('应用'),
            ),
          ],
        ),
      ],
    );
  }
}

class _DisguiseField extends StatefulWidget {
  const _DisguiseField({
    required this.label,
    required this.helper,
    required this.value,
    required this.enabled,
    required this.onSubmitted,
  });

  final String label;
  final String helper;
  final String value;
  final bool enabled;
  final ValueChanged<String> onSubmitted;

  @override
  State<_DisguiseField> createState() => _DisguiseFieldState();
}

class _DisguiseFieldState extends State<_DisguiseField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant _DisguiseField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 点「一键恢复默认伪装」后把输入框同步清空。
    if (oldWidget.value != widget.value && _controller.text != widget.value) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: _controller,
        enabled: widget.enabled,
        onSubmitted: widget.onSubmitted,
        decoration: InputDecoration(
          labelText: widget.label,
          helperText: widget.helper,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }
}
