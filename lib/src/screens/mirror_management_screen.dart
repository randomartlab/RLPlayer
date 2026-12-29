import 'package:flutter/material.dart';
import '../widgets/account_login_dialog.dart';
import 'package:provider/provider.dart';

import '../providers/mirror_provider.dart';
import '../utils/ui_tokens.dart';

/// 服务器与账号：备用源管理、作品源跟随开关及站点独立登录。
class MirrorManagementScreen extends StatefulWidget {
  const MirrorManagementScreen({super.key});

  @override
  State<MirrorManagementScreen> createState() => _MirrorManagementScreenState();
}

class _MirrorManagementScreenState extends State<MirrorManagementScreen> {
  bool _testing = false;

  Future<void> _runSpeedTest() async {
    setState(() => _testing = true);
    try {
      await context.read<MirrorProvider>().speedTest();
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _addMirror() async {
    final mirror = context.read<MirrorProvider>();
    final host = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddSourceDialog(mirror: mirror),
    );
    if (host == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          mirror.followSourceForWorks
              ? '已添加并切换到 $host'
              : '已添加并选中 $host；网络作品仍使用 ${mirror.worksHost}，开启跟随后即可切换',
        ),
      ),
    );
  }

  Future<void> _showLoginDialog() async {
    final mirror = context.read<MirrorProvider>();
    final host = mirror.activeHost;
    final data = await showDialog<AccountLoginData>(
      context: context,
      builder: (_) => AccountLoginDialog(host: host),
    );
    if (data == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (mirror.activeHost != host) {
      messenger.showSnackBar(
        const SnackBar(content: Text('选中站点已变化，请重新打开登录窗口')),
      );
      return;
    }
    try {
      final user = await mirror.login(
        data.name,
        data.password,
        remember: data.remember,
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            mirror.tokenStoreError == null
                ? '已登录 $host：${user.name}'
                : '已登录 $host，但${mirror.tokenStoreError}',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('登录失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mirror = context.watch<MirrorProvider>();
    final scheme = Theme.of(context).colorScheme;
    final selectedSiteLoggedIn =
        mirror.currentUser != null && mirror.loginHost == mirror.activeHost;

    return Scaffold(
      appBar: AppBar(title: const Text('服务器与账号')),
      body: ListView(
        padding: const EdgeInsets.all(UiSpacing.medium),
        children: [
          // ---- 账号 ----
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.large,
                    ),
                    child: Text(
                      '账号',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  ListTile(
                    leading: CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(
                        selectedSiteLoggedIn
                            ? Icons.person
                            : Icons.person_outline,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    title: Text(
                      selectedSiteLoggedIn
                          ? mirror.currentUser!.name
                          : '选中站点未登录（游客浏览）',
                    ),
                    subtitle: Text(
                      mirror.currentUser == null
                          ? '登录将连接选中站点：${mirror.activeHost}'
                          : '${selectedSiteLoggedIn ? '登录于' : '其他站点已有会话：'} '
                                '${mirror.loginHost ?? mirror.activeHost}'
                                '${selectedSiteLoggedIn ? '' : '\n选中站点需单独登录：${mirror.activeHost}'}'
                                '\n记住账号：'
                                '${mirror.rememberedHosts.isNotEmpty ? '已记住（${mirror.rememberedHosts.join('、')}）' : '未勾选（token 过期需手动重登）'}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.large,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '账号按站点独立登录，Token 不会跨站点复用。登录和账号操作不会改变已固定的作品源。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: UiSpacing.small),
                        if (selectedSiteLoggedIn)
                          TextButton(
                            onPressed: () => mirror.logout(),
                            child: const Text('登出选中站点'),
                          )
                        else
                          FilledButton.tonal(
                            onPressed: _showLoginDialog,
                            child: const Text('登录选中站点'),
                          ),
                      ],
                    ),
                  ),
                  if (mirror.tokenStoreError != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: UiSpacing.large,
                        vertical: UiSpacing.small,
                      ),
                      child: Text(
                        '⚠ ${mirror.tokenStoreError}',
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: scheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: UiSpacing.medium),

          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  title: const Text('网络作品跟随切换源'),
                  subtitle: const Text(
                    '默认开启：网络作品列表、搜索、详情、文件树及本地作品的网络资料随选中站点切换。'
                    '\n关闭后保留关闭时的作品源，此后只切换账号站点；重新开启立即跟随选中站点。设置会在重启后保留。',
                  ),
                  value: mirror.followSourceForWorks,
                  onChanged: (value) => mirror.setFollowSourceForWorks(value),
                ),
                ListTile(
                  title: const Text('实际作品源'),
                  subtitle: SelectableText(mirror.worksHost),
                ),
                ListTile(
                  title: const Text('选中站点（账号登录）'),
                  subtitle: SelectableText(mirror.activeHost),
                ),
              ],
            ),
          ),
          const SizedBox(height: UiSpacing.medium),

          // ---- 镜像测速选优 ----
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.large,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '站点与备用源',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        Wrap(
                          spacing: UiSpacing.small,
                          children: [
                            TextButton.icon(
                              onPressed: _testing ? null : _runSpeedTest,
                              icon: _testing
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.speed, size: 18),
                              label: const Text('测速'),
                            ),
                            TextButton.icon(
                              icon: const Icon(Icons.add, size: 20),
                              label: const Text('添加备用源'),
                              onPressed: _addMirror,
                            ),
                          ],
                        ),
                        Text(
                          '点击整行选择并关闭自动选优。禁用源不参与测速，手动选择会重新启用。仅支持兼容 Kikoeru API 的服务器。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('自动测速选优'),
                    subtitle: const Text(
                      '冷启动与连续失败 3 次后，在已启用的站点中选择低延迟源；作品是否跟随由上方开关决定',
                    ),
                    value: mirror.autoSelect,
                    onChanged: (value) =>
                        mirror.pinMirror(value ? null : mirror.activeHost),
                  ),
                  RadioGroup<String>(
                    groupValue: mirror.activeHost,
                    onChanged: (host) {
                      if (host != null) {
                        // 手动选择固定账号站点，作品是否切换由跟随开关决定。
                        mirror.pinMirror(host);
                      }
                    },
                    child: Column(
                      children: [
                        for (final instance in mirror.mirrors)
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ListTile(
                                leading: Radio<String>(value: instance.host),
                                title: Text(instance.label),
                                subtitle: Text(
                                  '${instance.host}'
                                  '${instance.latencyMs != null ? '\n${instance.latencyMs} ms' : ''}'
                                  '${instance.enabled ? '' : '\n已禁用测速，点击可启用并选择'}'
                                  '${instance.host == MirrorProvider.defaultHost ? '\n内置' : ''}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                onTap: () => mirror.pinMirror(instance.host),
                              ),
                              if (instance.host != MirrorProvider.defaultHost)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: UiSpacing.large,
                                  ),
                                  child: Wrap(
                                    alignment: WrapAlignment.end,
                                    spacing: UiSpacing.small,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      const Text('参与测速'),
                                      Switch(
                                        value: instance.enabled,
                                        onChanged: (value) =>
                                            mirror.setMirrorEnabled(
                                              instance.host,
                                              value,
                                            ),
                                      ),
                                      IconButton(
                                        tooltip: '删除备用源',
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () =>
                                            mirror.removeMirror(instance.host),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: UiSpacing.medium),

          // ---- 登录诊断（不连 adb 也能判断"写不进去"还是"被删了"）----
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.large,
                    ),
                    child: Text(
                      '登录诊断',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  if (mirror.authLog.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: UiSpacing.large,
                        vertical: UiSpacing.small,
                      ),
                      child: Text(
                        '本次启动暂无登录记录',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    )
                  else
                    for (final line in mirror.authLog.reversed)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: UiSpacing.large,
                          vertical: 2,
                        ),
                        child: SelectableText(
                          line,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog({required this.mirror});

  final MirrorProvider mirror;

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _addressController = TextEditingController();
  String? _addressError;
  String? _submitError;
  String? _addedHost;
  bool _submitting = false;

  @override
  void dispose() {
    _nameController.dispose();
    _addressController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || !_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _addressError = null;
      _submitError = null;
    });
    try {
      final mirror = widget.mirror;
      if (_addedHost == null) {
        final added = await mirror.addMirror(
          _addressController.text.trim(),
          label: _nameController.text.trim(),
        );
        if (!mounted) return;
        if (!added) {
          setState(() {
            _addressError = '该地址已存在，请取消后点击列表中的对应源切换';
          });
          return;
        }
        _addedHost = mirror.mirrors.last.host;
      }
      await mirror.pinMirror(_addedHost!);
      if (mounted) Navigator.of(context).pop(_addedHost);
    } on FormatException catch (error) {
      if (mounted) setState(() => _addressError = error.message);
    } catch (error) {
      if (mounted) {
        setState(() => _submitError = '添加或切换失败，请重试：$error');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_submitting,
      child: AlertDialog(
        scrollable: true,
        title: const Text('添加备用源'),
        content: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '服务器必须兼容 Kikoeru API，无法接入任意网页。'
                '\n接受域名或 HTTP(S) 根地址，可带端口；不要填写路径、查询参数、片段或账号密码。'
                '\nasmr.one、asmr-100/200/300 的官方前台网址会自动识别为对应 API 地址，其他自建源请填写 API 根地址。',
              ),
              const SizedBox(height: UiSpacing.medium),
              TextFormField(
                controller: _nameController,
                enabled: !_submitting && _addedHost == null,
                decoration: const InputDecoration(labelText: '名称（可选）'),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: UiSpacing.medium),
              TextFormField(
                controller: _addressController,
                enabled: !_submitting && _addedHost == null,
                autofocus: true,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'API 地址（必填）',
                  hintText: 'api.example.com 或 https://example.com:8080',
                  errorText: _addressError,
                  errorMaxLines: 6,
                ),
                validator: (value) =>
                    value == null || value.trim().isEmpty ? '请输入 API 地址' : null,
                onChanged: (_) {
                  if (_addressError != null) {
                    setState(() => _addressError = null);
                  }
                },
                onFieldSubmitted: (_) => _submit(),
              ),
              if (!widget.mirror.followSourceForWorks) ...[
                const SizedBox(height: UiSpacing.medium),
                const Text(
                  '作品跟随已关闭：添加并切换只选中账号站点。要让网络作品使用新源，请在返回后开启「网络作品跟随切换源」。',
                ),
              ],
              if (_submitError != null) ...[
                const SizedBox(height: UiSpacing.medium),
                Text(
                  _submitError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: Text(_submitting ? '正在添加并切换…' : '添加并切换'),
          ),
        ],
      ),
    );
  }
}
