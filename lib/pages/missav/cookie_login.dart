import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/tools/translations.dart';

Future<void> showMissAvCookieLogin(BuildContext context,
        {MissAvNetwork? network}) =>
    showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _MissAvCookieLogin(network ?? MissAvNetwork()));

class _MissAvCookieLogin extends StatefulWidget {
  const _MissAvCookieLogin(this.network);
  final MissAvNetwork network;

  @override
  State<_MissAvCookieLogin> createState() => _MissAvCookieLoginState();
}

class _MissAvCookieLoginState extends State<_MissAvCookieLogin> {
  final controller = TextEditingController();
  bool validating = false;
  String? error;

  bool current() => mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<void> submit() async {
    if (validating) return;
    setState(() {
      validating = true;
      error = null;
    });
    final result = await widget.network
        .loginWithCookies(controller.text, isCurrent: current);
    if (!current()) return;
    if (result.error) {
      setState(() {
        validating = false;
        final raw = result.errorMessage ?? '登录失败';
        error = loginErrorHint(raw) ?? raw.tl;
      });
    } else {
      Navigator.of(context).pop();
      showToast(message: 'Cookie 登录成功'.tl);
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !validating,
      child: AlertDialog(
          scrollable: true,
          title: Text('Cookie 登录'.tl),
          content: SizedBox(
              width: double.maxFinite,
              child: TextField(
                  key: const Key('missav-cookie-input'),
                  controller: controller,
                  minLines: 4,
                  maxLines: 8,
                  autocorrect: false,
                  enableSuggestions: false,
                  readOnly: validating,
                  decoration: InputDecoration(
                      labelText: 'Cookie',
                      border: const OutlineInputBorder(),
                      errorText: error,
                      errorMaxLines: 3))),
          actions: [
            TextButton(
                onPressed:
                    validating ? null : () => Navigator.of(context).pop(),
                child: Text('取消'.tl)),
            FilledButton.icon(
                onPressed: validating ? null : submit,
                icon: validating
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: Text('登录'.tl)),
          ]));
}
