import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart' show loginErrorHint;
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/tools/translations.dart';

Future<void> showRule34VideoLoginSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const _Rule34VideoLoginSheet(),
  );
}

class _Rule34VideoLoginSheet extends StatefulWidget {
  const _Rule34VideoLoginSheet();

  @override
  State<_Rule34VideoLoginSheet> createState() => _Rule34VideoLoginSheetState();
}

class _Rule34VideoLoginSheetState extends State<_Rule34VideoLoginSheet> {
  final _formKey = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _submitting = false;
  bool _verifying = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || _verifying || !_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final result = await Rule34VideoNetwork().login(
      username: _username.text,
      password: _password.text,
    );
    if (!mounted) return;
    if (result.error) {
      setState(() {
        _submitting = false;
        _error = result.errorMessageWithoutNull.tl;
      });
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _verify(CloudflareException error) async {
    if (_submitting || _verifying) return;
    setState(() => _verifying = true);
    var verified = false;
    try {
      await passCloudflare(error, () => verified = true);
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
    if (verified && mounted) await _submit();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final challenge = CloudflareException.fromString(_error ?? '');
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, 24, 24, bottomInset + 24),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('登录 Rule34Video'.tl,
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 20),
            TextFormField(
              controller: _username,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.username],
              decoration: InputDecoration(labelText: '邮箱或用户名'.tl),
              validator: (value) =>
                  value == null || value.trim().isEmpty ? '请输入邮箱或用户名'.tl : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              obscureText: _obscurePassword,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: '密码'.tl,
                suffixIcon: IconButton(
                  tooltip: (_obscurePassword ? '显示密码' : '隐藏密码').tl,
                  onPressed: _submitting
                      ? null
                      : () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                  icon: Icon(_obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined),
                ),
              ),
              onFieldSubmitted: (_) => _submit(),
              validator: (value) =>
                  value == null || value.isEmpty ? '请输入密码'.tl : null,
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                  challenge == null
                      ? loginErrorHint(_error!) ?? _error!
                      : '需要进行Cloudflare验证'.tl,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
              if (challenge != null)
                TextButton.icon(
                  onPressed: _submitting || _verifying
                      ? null
                      : () => _verify(challenge),
                  icon: const Icon(Icons.verified_user_outlined),
                  label: Text('继续验证'.tl),
                ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _submitting || _verifying ? null : _submit,
              icon: _submitting || _verifying
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.login),
              label: Text('登录'.tl),
            ),
          ],
        ),
      ),
    );
  }
}
