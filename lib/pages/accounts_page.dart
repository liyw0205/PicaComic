import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/pages/ehentai/accounts.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:url_launcher/url_launcher_string.dart';

class AccountsPageLogic extends StateController {
  int group = 0;
  final _reLogin = <String, bool>{};
  final _loginAction = <String, bool>{};
  final _logout = <String, bool>{};
  final _accountListeners = <(Listenable, VoidCallback)>[];

  void watchAccounts() {
    final sources = ComicSource.sources.toList();
    final accountSources = sources.where((source) => source.account != null);
    if (accountSources.isNotEmpty &&
        accountSources
            .every((source) => videoSourceKeys.contains(source.key))) {
      group = 1;
    }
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

  void selectGroup(int value) {
    if (group == value) return;
    group = value;
    update();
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

  String _accountSummary(ComicSource source) {
    if (!source.isLogin) return '未登录，点击登录'.tl;
    final details = <String>[];
    for (final item in source.account!.infoItems) {
      final data = item.data;
      if (data == null) continue;
      final value = data().trim();
      if (value.isNotEmpty && value != '已登录'.tl) details.add(value);
    }
    if (source.key == 'iwara') {
      final name = source.data['iwaraUsername']?.toString().trim() ?? '';
      if (name.isNotEmpty && !name.contains('{}')) details.insert(0, name);
    }
    if (details.isNotEmpty) return details.toSet().join(' · ');
    return '已登录'.tl;
  }

  void _refreshAccountUi(AccountsPageLogic controller) {
    if (!controller.isDisposed) controller.update();
    StateController.findOrNull(tag: 'me_page')?.update();
  }

  Future<void> _runLoginEntry(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
    Future<void> Function() action,
  ) async {
    if (controller.isDisposed ||
        controller._loginAction[source.key] == true ||
        controller._logout[source.key] == true) {
      return;
    }
    controller._loginAction[source.key] = true;
    controller.update();
    try {
      await action();
      await source.saveData();
    } catch (_) {
      if (context.mounted && !controller.isDisposed) {
        showToast(message: '登录失败'.tl);
      }
    } finally {
      controller._loginAction.remove(source.key);
      _refreshAccountUi(controller);
    }
  }

  Future<void> _openLogin(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
  ) async {
    if (controller.isDisposed || !context.mounted) return;
    final account = source.account!;
    final hasLogin = account.onLogin != null || account.login != null;
    if (!hasLogin && account.loginActions.isEmpty) {
      showToast(message: '暂无可用的登录方式'.tl);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('选择登录方式'.tl,
                  style: Theme.of(sheetContext).textTheme.titleMedium),
              const SizedBox(height: 8),
              ..._loginTiles(
                context,
                source,
                controller,
                closeContext: sheetContext,
              ),
              ..._cookieManagementTiles(context, source, sheetContext),
            ],
          ),
        ),
      ),
    );
  }

  Iterable<Widget> _cookieManagementTiles(
    BuildContext context,
    ComicSource source,
    BuildContext sheetContext,
  ) sync* {
    if (source.key != 'ehentai') return;
    yield ListTile(
      key: Key('account-cookies-${source.key}'),
      leading: const Icon(Icons.cookie_outlined),
      title: Text('Cookie 管理'.tl),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        if (ModalRoute.of(sheetContext)?.isCurrent != true) return;
        Navigator.pop(sheetContext);
        await context.to(() => const CookieManagementPage());
      },
    );
  }

  List<Widget> _loginTiles(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller, {
    required BuildContext closeContext,
  }) {
    final account = source.account!;
    final logged = source.isLogin;
    final tiles = <Widget>[];
    void closeSheet() {
      if (ModalRoute.of(closeContext)?.isCurrent == true) {
        Navigator.of(closeContext).pop();
      }
    }

    if (!logged && (account.onLogin != null || account.login != null)) {
      tiles.add(ListTile(
        key: Key('account-login-${source.key}'),
        leading: const Icon(Icons.login),
        title: Text('登录'.tl),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          closeSheet();
          unawaited(_runLoginEntry(
            context,
            source,
            controller,
            () async {
              if (account.onLogin != null) {
                await account.onLogin!(context);
              }
              if (account.login != null && context.mounted) {
                await context.to(
                  () => _LoginPage(
                    login: account.login!,
                    registerWebsite: account.registerWebsite,
                  ),
                );
              }
            },
          ));
        },
      ));
    }
    for (final action in account.loginActions) {
      tiles.add(ListTile(
        key: Key('account-login-${source.key}-${action.title}'),
        leading: Icon(action.icon ?? Icons.public),
        title: Text(
            (logged ? action.loggedInTitle ?? action.title : action.title).tl),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          closeSheet();
          unawaited(_runLoginEntry(
            context,
            source,
            controller,
            () => action.onLogin(context),
          ));
        },
      ));
    }
    return tiles;
  }

  Future<void> _relogin(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
  ) async {
    if (controller.isDisposed ||
        controller._reLogin[source.key] == true ||
        controller._loginAction[source.key] == true ||
        controller._logout[source.key] == true) {
      return;
    }
    final login = source.account!.login;
    if (login == null) return;
    final account = source.data['account'];
    if (account is! List ||
        account.length < 2 ||
        account[0] is! String ||
        account[1] is! String) {
      showToast(message: '无数据'.tl);
      return;
    }
    controller._reLogin[source.key] = true;
    controller.update();
    try {
      final res = await login(account[0], account[1]);
      if (!context.mounted || controller.isDisposed) return;
      showToast(
          message: res.error ? res.errorMessage ?? '网络错误'.tl : '重新登录成功'.tl);
    } catch (_) {
      if (context.mounted && !controller.isDisposed) {
        showToast(message: '网络错误'.tl);
      }
    } finally {
      controller._reLogin.remove(source.key);
      _refreshAccountUi(controller);
    }
  }

  Future<void> _logoutSource(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
  ) async {
    if (controller.isDisposed || controller._logout[source.key] == true) return;
    controller._logout[source.key] = true;
    controller.update();
    try {
      await source.account?.logout();
      source.data['account'] = null;
      await source.saveData();
    } catch (error, stack) {
      final reason = safeNetworkError(error);
      Log.warning(
          'Accounts', 'Logout failed for ${source.key}: $reason\n$stack');
      if (context.mounted && !controller.isDisposed) {
        showToast(message: '退出登录失败：$reason');
      }
    } finally {
      controller._logout.remove(source.key);
      _refreshAccountUi(controller);
    }
  }

  void setClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(message: '已复制'.tl, icon: const Icon(Icons.check));
  }

  Future<void> _showOnlineActions(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
  ) async {
    final actions = <Widget>[
      ListTile(
        leading: const Icon(Icons.copy_outlined),
        title: Text('复制账号信息'.tl),
        subtitle: Text('只复制昵称、账号 ID 等非凭据资料'.tl),
        onTap: () {
          Navigator.pop(context);
          try {
            final details = <String>[
              '${source.name.tl}：${_accountSummary(source)}'
            ];
            for (final item in source.account!.infoItems) {
              final data = item.data;
              if (data == null) continue;
              final value = data().trim();
              if (value.isNotEmpty && value != '已登录'.tl) {
                details.add('${item.title.tl}：$value');
              }
            }
            setClipboard(details.toSet().join('\n'));
          } catch (_) {
            showToast(message: '无法读取账号信息'.tl);
          }
        },
      ),
    ];
    final refreshToken = source.data['iwaraRefreshToken'];
    if (source.key == 'iwara' &&
        refreshToken is String &&
        refreshToken.isNotEmpty) {
      actions.add(ListTile(
        leading: const Icon(Icons.key_outlined),
        title: Text('复制 Iwara Token'.tl),
        subtitle: Text('复制敏感登录凭据'.tl),
        onTap: () async {
          Navigator.pop(context);
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text('复制敏感凭据？'.tl),
              content: Text('Token 可用于访问账号，请勿分享，并在使用后清除剪贴板。'.tl),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: Text('取消'.tl)),
                FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: Text('确认复制'.tl)),
              ],
            ),
          );
          if (confirmed == true) setClipboard(refreshToken);
        },
      ));
    }
    actions.add(ListTile(
      key: Key('account-logout-${source.key}'),
      leading: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
      title: Text('退出登录'.tl),
      onTap: () {
        if (controller._logout[source.key] == true) return;
        Navigator.pop(context);
        unawaited(_logoutSource(context, source, controller));
      },
    ));
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final methods = [
          ..._reloginTiles(context, source, controller, sheetContext),
          ..._loginTiles(context, source, controller,
              closeContext: sheetContext),
          ..._cookieManagementTiles(context, source, sheetContext),
        ];
        return SafeArea(
            child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
                title: Text(source.name.tl),
                subtitle: Text(_accountSummary(source))),
            if (methods.isNotEmpty) ...[
              const Divider(),
              Text('登录方式'.tl, style: Theme.of(context).textTheme.titleSmall),
              ...methods,
            ],
            const Divider(),
            ...actions,
          ]),
        ));
      },
    );
  }

  Iterable<Widget> _accountInfoWidgets(
    BuildContext context,
    ComicSource source,
  ) sync* {
    for (final item in source.account!.infoItems) {
      if (item.builder != null) {
        yield item.builder!(context);
        continue;
      }
      final data = item.data;
      if (data == null) continue;
      final value = data().trim();
      if (value.isEmpty) continue;
      final row = Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Row(children: [
          Text(
            item.title.tl,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ]),
      );
      if (item.onTap != null) {
        yield InkWell(onTap: item.onTap, child: row);
      } else {
        yield row;
      }
    }
  }

  Iterable<Widget> _reloginTiles(
    BuildContext context,
    ComicSource source,
    AccountsPageLogic controller,
    BuildContext sheetContext,
  ) sync* {
    final account = source.account!;
    final login = account.login;
    if (account.allowReLogin &&
        login != null &&
        source.data['account'] is! String &&
        source.key != 'picacg') {
      yield ListTile(
        key: Key('account-relogin-${source.key}'),
        leading: const Icon(Icons.refresh),
        title: Text('重新登录'.tl),
        subtitle: Text('如果登录失效点击此处'.tl),
        onTap: () {
          if (ModalRoute.of(sheetContext)?.isCurrent != true) return;
          Navigator.pop(sheetContext);
          unawaited(_relogin(context, source, controller));
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    var body = StateBuilder<AccountsPageLogic>(
      init: AccountsPageLogic(),
      initState: (logic) => logic.watchAccounts(),
      builder: (logic) {
        final sources = ComicSource.sources
            .where((source) =>
                source.account != null &&
                videoSourceKeys.contains(source.key) == (logic.group == 1))
            .toList();
        return CloudflareScopeMarker.sources(
          sources.map((source) => source.key).toSet(),
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: 0, label: Text('漫画账号'.tl)),
                      ButtonSegment(value: 1, label: Text('视频账号'.tl)),
                    ],
                    selected: {logic.group},
                    onSelectionChanged: (value) =>
                        logic.selectGroup(value.single),
                  ),
                ),
              ),
              SliverList(
                delegate: SliverChildListDelegate(
                  buildContent(context, logic, sources).toList(),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: context.padding.bottom),
              )
            ],
          ),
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

  Iterable<Widget> buildContent(BuildContext context,
      AccountsPageLogic controller, List<ComicSource> sources) sync* {
    for (var element in sources) {
      final bool logged = element.isLogin;
      final bool loading = controller._loginAction[element.key] == true ||
          controller._reLogin[element.key] == true ||
          controller._logout[element.key] == true;
      final colors = Theme.of(context).colorScheme;
      yield Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              InkWell(
                key: Key('account-card-${element.key}'),
                onTap: loading
                    ? null
                    : () => logged
                        ? _showOnlineActions(context, element, controller)
                        : _openLogin(context, element, controller),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                  child: Row(children: [
                    _AccountAvatar(sourceKey: element.key, logged: logged),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            element.name.tl,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            logged ? _accountSummary(element) : '未登录，点击登录'.tl,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    if (loading)
                      const SizedBox.square(
                          dimension: 24,
                          child: CircularProgressIndicator(strokeWidth: 2))
                    else
                      Icon(
                        logged ? Icons.more_horiz : Icons.login,
                        color: colors.onSurfaceVariant,
                      ),
                  ]),
                ),
              ),
              if (logged) ..._accountInfoWidgets(context, element),
              const SizedBox(height: 4),
            ],
          ),
        ),
      );
    }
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
  bool verifying = false;
  String? error;

  CloudflareException? get _challenge =>
      CloudflareException.fromString(error ?? '');
  String? _challengeOrigin;

  /// The form is already showing its own "继续验证" button for this challenge,
  /// so the floating edge entry would duplicate the same verification UI.
  void _markChallenge(String? origin) {
    if (_challengeOrigin == origin) return;
    final center = CloudflareChallengeCenter.instance;
    if (_challengeOrigin != null) {
      center.setPageOwnedChallenge(_challengeOrigin!, false);
    }
    _challengeOrigin = origin;
    if (origin != null) center.setPageOwnedChallenge(origin, true);
  }

  @override
  void dispose() {
    _markChallenge(null);
    super.dispose();
  }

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
        if (_challenge != null) ...[
          const SizedBox(height: 16),
          Text("需要进行Cloudflare验证".tl,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
          TextButton.icon(
            key: const Key('login-cf-verify'),
            onPressed: loading || verifying ? null : verify,
            icon: const Icon(Icons.verified_user_outlined),
            label: Text(verifying ? "验证中…".tl : "继续验证".tl),
          ),
        ],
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
    if (loading || verifying) return;
    if (username.isEmpty || password.isEmpty) {
      showToast(message: "不能为空".tl, icon: const Icon(Icons.error_outline));
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    unawaited(_login());
  }

  Future<void> _login() async {
    try {
      final value = await widget.login(username, password);
      if (!mounted) return;
      if (value.error) {
        final message = value.errorMessage ?? "网络错误".tl;
        final challenge = CloudflareException.fromString(message);
        setState(() {
          loading = false;
          error = challenge == null ? null : message;
        });
        _markChallenge(challenge == null ? null : challenge.url);
        if (challenge == null) showToast(message: message);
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

  /// Runs the shared edge verification flow. API paths render as JSON in a
  /// WebView, so challenges from an `/api/` endpoint are verified on the site
  /// root instead.
  Future<void> verify() async {
    final challenge = _challenge;
    if (challenge == null || loading || verifying) return;
    setState(() => verifying = true);
    var verified = false;
    try {
      final parsed = Uri.tryParse(challenge.url);
      final target = parsed != null && parsed.path.startsWith('/api/')
          ? CloudflareException(parsed.origin,
              originalRequest: challenge.originalRequest,
              challengeHeader: challenge.challengeHeader)
          : challenge;
      await passCloudflare(target, () => verified = true);
    } catch (_) {
      // Verification failures stay on the form; the retry below is skipped.
    } finally {
      if (mounted) setState(() => verifying = false);
    }
    if (verified) {
      _markChallenge(null);
      if (mounted) login();
    }
  }
}

/// Bundled site icon for each built-in source, falling back to a monogram when
/// an added source has no icon yet. Add new icons under images/source_icons/<key>.png
/// and they are picked up automatically without changing this widget.
class _AccountAvatar extends StatelessWidget {
  const _AccountAvatar({required this.sourceKey, required this.logged});

  final String sourceKey;
  final bool logged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final asset = 'images/source_icons/$sourceKey.png';
    return Semantics(
      label: sourceKey,
      child: CircleAvatar(
        radius: 20,
        backgroundColor:
            logged ? colors.primaryContainer : colors.surfaceContainerHighest,
        child: ClipOval(
          child: Image.asset(
            asset,
            width: 40,
            height: 40,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => Icon(
              logged ? Icons.person : Icons.person_outline,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
