import 'package:flutter/material.dart';

import '../utils/ui_tokens.dart';

class AccountLoginData {
  const AccountLoginData(this.name, this.password, this.remember);
  final String name, password;
  final bool remember;
}

/// All fields and the checkbox share one scrollable viewport. Actions are
/// outside it, so keyboard / 200% text cannot overlap the remember control.
class AccountLoginDialog extends StatefulWidget {
  const AccountLoginDialog({super.key, required this.host});
  final String host;
  @override
  State<AccountLoginDialog> createState() => _AccountLoginDialogState();
}

class _AccountLoginDialogState extends State<AccountLoginDialog> {
  final _name = TextEditingController(), _password = TextEditingController();
  bool _remember = false;
  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_name.text.trim().isNotEmpty && _password.text.isNotEmpty) {
      Navigator.pop(
        context,
        AccountLoginData(_name.text.trim(), _password.text, _remember),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(UiSpacing.large),
    title: const Text('登录'),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.host,
            style: Theme.of(context).textTheme.bodySmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: UiSpacing.large),
          TextField(
            key: const Key('login-name'),
            controller: _name,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: '用户名'),
          ),
          const SizedBox(height: UiSpacing.large),
          TextField(
            key: const Key('login-password'),
            controller: _password,
            obscureText: true,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: '密码'),
          ),
          const SizedBox(height: UiSpacing.medium),
          CheckboxListTile(
            key: const Key('login-remember'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('记住账号'),
            value: _remember,
            onChanged: (v) => setState(() => _remember = v ?? false),
          ),
          Text(
            '勾选后将账号与密码加密保存在本机，用于登录过期后自动续登。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('登录')),
    ],
  );
}
