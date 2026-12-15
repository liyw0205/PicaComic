import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:url_launcher/url_launcher_string.dart';

class AccountsPageLogic extends StateController {
  final _reLogin = <String, bool>{};
  final _loginAction = <String, bool>{};
  final _logout = <String, bool>{};
  final _accountListeners = <(Listenable, VoidCallback)>[];

  void watchAccounts() {
    final sources = ComicSource.sources.toList();
    for (final source in sources) {
      final changes = source.account?.loginStateChanges;
      if (changes == null) continue;
      void changed() => update();
      changes.addListener(changed);
      _accountListeners.add((changes, changed));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      for (final source in sources) {
        if (isDisposed) return;
        if (_loginAction[source.key] == true || _logout[source.key] == true)
          continue;
        try {
          await source.account?.refreshLogin?.call();
        } catch (_) {
          // Unavailable account checks preserve the last confirmed state.
        }
        if (!isDisposed) update();
      }
    });
  }

  @override
  void dispose() {
    for (final (changes, listener) in _accountListeners) {
      changes.removeListener(listener);
    }
    _accountListeners.clear();
    super.dispose();
  }
}

class AccountsPage extends StatelessWidget {
  const AccountsPage({super.key});

  @override
  Widget build(BuildContext context) {
    var body = StateBuilder<AccountsPageLogic>(
      init: AccountsPageLogic(),
      initState: (logic) => logic.watchAccounts(),
      builder: (logic) {
        return CustomScrollView(
          slivers: [
            SliverList(
              delegate: SliverChildListDelegate(
                buildContent(context, logic).toList(),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.only(bottom: context.padding.bottom),
            )
          ],
        );
      },
    );

    if (PopupIndicatorWidget.maybeOf(context) != null) {
      return PopUpWidgetScaffold(title: "账号管理".tl, body: body);
    } else {
      return Scaffold(
        appBar: AppBar(
          title: Text("账号管理".tl),
        ),
        body: body,
      );
    }
  }

  Iterable<Widget> buildContent(
      BuildContext context, AccountsPageLogic controller) sync* {
    var sources =
        ComicSource.sources.where((element) => element.account != null);
    if (sources.isEmpty) return;

    for (var element in sources) {
      final bool logged = element.isLogin;
      yield Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Text(
          element.name.tl,
          style: const TextStyle(fontSize: 20),
        ),
      );
      if (!logged &&
          (element.account!.onLogin != null ||
              element.account!.login != null)) {
        yield ListTile(
          title: Text("登录".tl),
          onTap: () async {
            if (controller.isDisposed ||
                controller._loginAction[element.key] == true ||
                controller._logout[element.key] == true) return;
            if (element.account!.onLogin != null) {
              await element.account!.onLogin!(context);
            }
            if (element.account!.login != null && context.mounted) {
              await context.to(
                () => _LoginPage(
                  login: element.account!.login!,
                  registerWebsite: element.account!.registerWebsite,
                ),
              );
              try {
                await element.saveData();
              } catch (_) {
                if (context.mounted) showToast(message: "保存失败".tl);
              }
            }
            if (!controller.isDisposed) controller.update();
            StateController.findOrNull(tag: "me_page")?.update();
          },
        );
      }
      for (final action in element.account!.loginActions) {
        final loading = controller._loginAction[element.key] == true;
        yield ListTile(
          title: Text(
              (logged ? action.loggedInTitle ?? action.title : action.title)
                  .tl),
          trailing: loading
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(action.icon ?? Icons.public),
          onTap: () async {
            if (controller.isDisposed ||
                controller._loginAction[element.key] == true ||
                controller._reLogin[element.key] == true ||
                controller._logout[element.key] == true) {
              return;
            }
            controller._loginAction[element.key] = true;
            controller.update();
            try {
              await action.onLogin(context);
            } catch (_) {
              if (context.mounted && !controller.isDisposed) {
                showToast(message: '登录失败'.tl);
              }
            } finally {
              controller._loginAction.remove(element.key);
              if (!controller.isDisposed) controller.update();
              StateController.findOrNull(tag: 'me_page')?.update();
            }
          },
        );
      }
      if (logged) {
        for (var item in element.account!.infoItems) {
          if (item.builder != null) {
            yield item.builder!(context);
          } else {
            yield ListTile(
              title: Text(item.title.tl),
              subtitle: item.data == null ? null : Text(item.data!()),
              onTap: item.onTap,
            );
          }
        }
        final login = element.account!.login;
        if (element.account!.allowReLogin &&
            login != null &&
            element.data['account'] is! String) {
          bool loading = controller._reLogin[element.key] == true;
          yield ListTile(
            title: Text("重新登录".tl),
            subtitle: Text("如果登录失效点击此处".tl),
            onTap: () async {
              if (controller.isDisposed ||
                  controller._reLogin[element.key] == true ||
                  controller._loginAction[element.key] == true ||
                  controller._logout[element.key] == true) {
                return;
              }
              final account = element.data["account"];
              if (account is! List ||
                  account.length < 2 ||
                  account[0] is! String ||
                  account[1] is! String) {
                showToast(message: "无数据".tl);
                return;
              }
              controller._reLogin[element.key] = true;
              controller.update();
              try {
                final res = await login(account[0], account[1]);
                if (!context.mounted || controller.isDisposed) return;
                showToast(
                    message: res.error
                        ? res.errorMessage ?? "网络错误".tl
                        : "重新登录成功".tl);
              } catch (_) {
                if (context.mounted && !controller.isDisposed) {
                  showToast(message: "网络错误".tl);
                }
              } finally {
                controller._reLogin.remove(element.key);
                controller.update();
                StateController.findOrNull(tag: "me_page")?.update();
              }
            },
            trailing: loading
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                    ),
                  )
                : const Icon(Icons.refresh),
          );
        }
        yield ListTile(
          title: Text("退出登录".tl),
          onTap: () async {
            if (controller.isDisposed ||
                controller._logout[element.key] == true ||
                controller._loginAction[element.key] == true ||
                controller._reLogin[element.key] == true) return;
            controller._logout[element.key] = true;
            controller.update();
            try {
              await element.account?.logout();
              element.data["account"] = null;
              await element.saveData();
            } catch (error, stack) {
              final reason = safeNetworkError(error);
              Log.warning('Accounts',
                  'Logout failed for ${element.key}: $reason\n$stack');
              if (context.mounted && !controller.isDisposed) {
                showToast(message: '退出登录失败：$reason');
              }
            } finally {
              controller._logout.remove(element.key);
              if (!controller.isDisposed) controller.update();
              StateController.findOrNull(tag: "me_page")?.update();
            }
          },
          trailing: controller._logout[element.key] == true
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.logout),
        );
      }
      yield const Divider();
    }
  }

  void setClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(message: "已复制".tl, icon: const Icon(Icons.check));
  }
}

class _LoginPage extends StatefulWidget {
  const _LoginPage({required this.login, this.registerWebsite});

  final LoginFunction login;

  final String? registerWebsite;

  @override
  State<_LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<_LoginPage> {
  String username = "";
  String password = "";
  bool loading = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(
        title: Text("登录".tl),
      ),
      body: Column(children: [
        const Spacer(),
        TextField(
          decoration: InputDecoration(
            labelText: "用户名".tl,
            border: const OutlineInputBorder(),
          ),
          onChanged: (s) {
            username = s;
          },
        ),
        const SizedBox(height: 16),
        TextField(
          decoration: InputDecoration(
            labelText: "密码".tl,
            border: const OutlineInputBorder(),
          ),
          obscureText: true,
          onChanged: (s) {
            password = s;
          },
          onSubmitted: (s) => login(),
        ),
        const SizedBox(height: 32),
        Button.filled(
          isLoading: loading,
          onPressed: login,
          child: Text("继续".tl),
        ),
        const Spacer(),
        if (widget.registerWebsite != null)
          TextButton(
            onPressed: () => launchUrlString(widget.registerWebsite!),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("注册".tl),
                const SizedBox(width: 4),
                const Icon(
                  Icons.open_in_new,
                  size: 16,
                ),
              ],
            ),
          ),
        if (UiMode.m1(context))
          SizedBox(
            height: MediaQuery.of(context).padding.bottom,
          ),
      ]).paddingLeft(32).paddingRight(32).paddingBottom(16),
    );
  }

  void login() {
    if (loading) return;
    if (username.isEmpty || password.isEmpty) {
      showToast(message: "不能为空".tl, icon: const Icon(Icons.error_outline));
      return;
    }
    setState(() {
      loading = true;
    });
    unawaited(_login());
  }

  Future<void> _login() async {
    try {
      final value = await widget.login(username, password);
      if (!mounted) return;
      if (value.error) {
        showToast(message: value.errorMessage ?? "网络错误".tl);
        setState(() {
          loading = false;
        });
      } else {
        showToast(message: "登录成功".tl, icon: const Icon(Icons.check));
        if (mounted) {
          context.pop();
        }
      }
    } catch (_) {
      if (!mounted) return;
      showToast(message: "网络错误".tl);
      setState(() {
        loading = false;
      });
    }
  }
}
