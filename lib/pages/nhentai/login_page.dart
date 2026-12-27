import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/network/nhentai_network/login_api.dart';
import 'package:pica_comic/tools/translations.dart';

class NhentaiLoginPage extends StatefulWidget {
  const NhentaiLoginPage({
    super.key,
    required this.login,
    required this.verify,
    required this.cookieLogin,
    required this.webLogin,
    this.webAutoLogin,
  });

  final Future<bool> Function(String username, String password)? webAutoLogin;

  final Future<void> Function(String username, String password, String captcha,
      CancelToken cancelToken) login;
  final Future<String?> Function(CancelToken cancelToken) verify;
  final Future<bool> Function(BuildContext context) cookieLogin;
  final Future<bool> Function() webLogin;

  @override
  State<NhentaiLoginPage> createState() => _NhentaiLoginPageState();
}

class _NhentaiLoginPageState extends State<NhentaiLoginPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  final _cancelToken = CancelToken();
  bool _busy = false;
  bool _obscure = true;
  String? _captcha;
  String? _error;

  @override
  void dispose() {
    _cancelToken.cancel();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _captcha = null;
      _error = null;
    });
    try {
      final token = await widget.verify(_cancelToken);
      if (mounted) setState(() => _captcha = token);
    } catch (error) {
      if (mounted) setState(() => _error = nhentaiLoginErrorText(error).tl);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final auto = widget.webAutoLogin;
    if (auto != null) {
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        final ok = await auto(_username.text.trim(), _password.text);
        if (!mounted) return;
        if (ok) {
          Navigator.of(context).pop(true);
        } else {
          setState(() {
            _busy = false;
            _error = '自动登录未完成：若人机验证未通过，可点击下方「通过网页登录」手动完成'.tl;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = '登录失败，请重试或使用网页登录'.tl;
          });
        }
      }
      return;
    }
    if (_captcha == null) return;
    final token = _captcha!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.login(
          _username.text.trim(), _password.text, token, _cancelToken);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _captcha = null;
          _error = nhentaiLoginErrorText(error).tl;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _alternative(Future<bool> Function() login) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final success = await login();
      if (mounted && success) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = nhentaiLoginErrorText(error).tl);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<bool>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelToken.cancel();
      },
      child: Scaffold(
        appBar: AppBar(title: Text('nhentai 登录'.tl)),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: AutofillGroup(
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextFormField(
                          controller: _username,
                          enabled: !_busy,
                          autofillHints: const [AutofillHints.username],
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          decoration: InputDecoration(
                            labelText: '用户名或邮箱'.tl,
                            border: const OutlineInputBorder(),
                          ),
                          validator: (value) => value?.trim().isNotEmpty == true
                              ? null
                              : '请输入用户名或邮箱'.tl,
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _password,
                          enabled: !_busy,
                          obscureText: _obscure,
                          autofillHints: const [AutofillHints.password],
                          autocorrect: false,
                          enableSuggestions: false,
                          onFieldSubmitted: (_) => unawaited(_submit()),
                          decoration: InputDecoration(
                            labelText: '密码'.tl,
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: (_obscure ? '显示密码' : '隐藏密码').tl,
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                              icon: Icon(_obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined),
                            ),
                          ),
                          validator: (value) =>
                              value?.isNotEmpty == true ? null : '请输入密码'.tl,
                        ),
                        const SizedBox(height: 16),
                        if (widget.webAutoLogin != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '点击登录后将打开官方登录页自动填入账号；若出现人机验证勾选框，点一下即可自动完成登录。',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant),
                            ),
                          )
                        else ...[
                          OutlinedButton.icon(
                            onPressed:
                                _busy ? null : () => unawaited(_verify()),
                            icon: Icon(_captcha == null
                                ? Icons.verified_user_outlined
                                : Icons.check_circle_outline),
                            label: Text((_captcha == null ? '验证' : '重新验证').tl),
                          ),
                          if (_captcha != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text('验证已完成'.tl),
                            ),
                        ],
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(_error!,
                                style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.error)),
                          ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _busy ||
                                  (widget.webAutoLogin == null &&
                                      _captcha == null)
                              ? null
                              : () => unawaited(_submit()),
                          child: _busy
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Text('登录'.tl),
                        ),
                        const SizedBox(height: 16),
                        TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => unawaited(_alternative(
                                  () => widget.cookieLogin(context))),
                          icon: const Icon(Icons.cookie_outlined),
                          label: Text('Cookie 登录'.tl),
                        ),
                        TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => unawaited(_alternative(widget.webLogin)),
                          icon: const Icon(Icons.open_in_browser),
                          label: Text('通过网页登录'.tl),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
