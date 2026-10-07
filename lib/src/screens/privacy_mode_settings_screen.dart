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
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('防社死模式')),
      body: ListView(
        padding: const EdgeInsets.all(UiSpacing.large),
        children: [
          Text(
            '开启后，通知栏与锁屏上的作品信息会被隐去，应用内封面一并模糊。'
            '关掉总开关时下面两项一律不生效（不留"关了还在糊"的状态）。',
            style: UiTextStyles.supporting.copyWith(
              color: scheme.onSurfaceVariant,
            ),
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
            subtitle: Text(settings.enabled
                ? '应用内封面与通知栏封面都糊掉'
                : '总开关关闭时不生效（关了还糊是最难解释的不一致）'),
            value: settings.blurCover,
            onChanged: settings.enabled ? store.setBlurCover : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('替换标题'),
            subtitle: const Text('通知栏/锁屏的标题与社团名一起隐去'),
            value: settings.maskTitle,
            onChanged: settings.enabled ? store.setMaskTitle : null,
          ),
          const SizedBox(height: UiSpacing.medium),
          _TitleField(store: store, settings: settings),
          const SizedBox(height: UiSpacing.large),
          Text(
            '说明：网络封面只在已下载到本地时才做模糊（边下载边糊会有"清晰封面闪一下"的'
            '窗口，那是漏洞不是性能问题）；没本地图时通知栏直接不显示封面。',
            style: UiTextStyles.supporting.copyWith(
              color: scheme.onSurfaceVariant,
            ),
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
  late final TextEditingController _controller =
      TextEditingController(text: widget.settings.customTitle);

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
              onPressed: () =>
                  widget.store.setCustomTitle(_controller.text),
              child: const Text('应用'),
            ),
          ],
        ),
      ],
    );
  }
}
