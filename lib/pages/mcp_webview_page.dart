import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/debug/mcp_webview_session.dart';
import 'package:pica_comic/debug/mcp_site_cookies.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/tools/translations.dart';

import 'webview.dart';

/// A dedicated browser page for inspecting source websites while developing
/// parsers. MCP tools keep a handle to the same controller while this page is
/// mounted.
class McpWebViewPage extends StatefulWidget {
  const McpWebViewPage({this.initialUrl = 'https://go.mintab.cn', super.key});

  final String initialUrl;

  static Route<void>? _activeRoute;

  static Future<void> open({String? initialUrl}) async {
    await McpSiteCookieController.instance.ready;
    final navigator = App.navigatorKey.currentState;
    if (navigator == null) throw StateError('应用导航未就绪');
    final route = _activeRoute;
    if (route != null && route.isActive) {
      if (initialUrl != null && initialUrl.trim().isNotEmpty) {
        await McpWebViewSession.instance.navigate(initialUrl);
      }
      return;
    }
    final target = initialUrl?.trim();
    if (target != null && target.isNotEmpty) {
      McpWebViewSession.validateUrl(target);
    }
    late final Route<void> created;
    created = MaterialPageRoute<void>(
      builder: (_) =>
          McpWebViewPage(initialUrl: target ?? 'https://go.mintab.cn'),
      settings: const RouteSettings(name: '/mcp-webview-debug'),
    );
    _activeRoute = created;
    final pushed = navigator.push(created);
    unawaited(pushed.whenComplete(() {
      if (identical(_activeRoute, created)) _activeRoute = null;
    }));
    await Future<void>.delayed(Duration.zero);
  }

  @override
  State<McpWebViewPage> createState() => _McpWebViewPageState();
}

class _McpWebViewPageState extends State<McpWebViewPage> {
  late final TextEditingController _address =
      TextEditingController(text: widget.initialUrl);
  InAppWebViewController? _controller;

  bool get _ready => _controller != null;

  Future<void> _syncPageState(InAppWebViewController controller) async {
    final current = (await controller.getUrl())?.toString();
    final title = await controller.getTitle() ?? '';
    McpWebViewSession.instance
        .setPageState(url: current, title: title, loading: false);
    if (mounted && current != null) {
      _address.text = current;
    }
  }

  Future<void> _go() async {
    final value = _address.text.trim();
    try {
      McpWebViewSession.validateUrl(value);
      await _controller?.loadUrl(urlRequest: URLRequest(url: WebUri(value)));
    } catch (error) {
      if (mounted) showToast(message: error.toString());
    }
  }

  Future<void> _jsConsole() async {
    if (_controller == null) {
      showToast(message: 'WebView 尚未就绪');
      return;
    }
    final source = TextEditingController();
    String result = '';
    var running = false;
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('JavaScript 控制台'),
          content: SizedBox(
            width: 560,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: source,
                minLines: 4,
                maxLines: 8,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  hintText: 'document.title',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              if (running)
                const LinearProgressIndicator()
              else
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 180),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      result.isEmpty ? '运行结果会显示在这里' : result,
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 12),
                    ),
                  ),
                ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: running ? null : () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: running
                  ? null
                  : () async {
                      setDialogState(() {
                        running = true;
                        result = '';
                      });
                      try {
                        final value = await _controller!
                            .evaluateJavascript(source: source.text);
                        result = _stringify(value);
                      } catch (error) {
                        result = '执行失败: $error';
                      }
                      if (context.mounted) {
                        setDialogState(() => running = false);
                      }
                    },
              child: const Text('运行'),
            ),
          ],
        ),
      ),
    );
    source.dispose();
  }

  static String _stringify(Object? value) {
    if (value == null) return 'null';
    if (value is String) return value;
    return value.toString();
  }

  Widget _siteIcon(String sourceKey, String name) => Image.asset(
        'images/source_icons/$sourceKey.png',
        width: 32,
        height: 32,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => CircleAvatar(
          radius: 16,
          child: Text(name.isEmpty ? '?' : name.characters.first,
              style: const TextStyle(fontSize: 13)),
        ),
      );

  Future<void> _showLoggedInDialog() async {
    final controller = McpSiteCookieController.instance;
    final busy = <String>{};
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final sources = controller.loggedInAccountSources();
          final colors = Theme.of(context).colorScheme;
          return AlertDialog(
            title: const Text('使用已登录账号数据'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '开关打开后，调试网页会带上该站点在账号管理页的登录 Cookie；关闭则不带。如果当前网页已经打开，需要点旁边的刷新按钮重新加载后才会生效。',
                    style: TextStyle(fontSize: 12, height: 1.4),
                  ),
                  const SizedBox(height: 8),
                  if (sources.isEmpty)
                    Text('账号管理页暂时没有已登录的来源',
                        style: TextStyle(
                            fontSize: 13, color: colors.onSurfaceVariant))
                  else
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final source in sources)
                              ListTile(
                                key: Key('mcp-login-item-${source.key}'),
                                contentPadding: EdgeInsets.zero,
                                leading: _siteIcon(source.key, source.name.tl),
                                title: Text(source.name.tl),
                                trailing: busy.contains(source.key)
                                    ? SizedBox.square(
                                        dimension: 22,
                                        child: CircularProgressIndicator(
                                            key: Key(
                                                'mcp-login-busy-${source.key}'),
                                            strokeWidth: 2))
                                    : Switch(
                                        key: Key(
                                            'mcp-login-switch-${source.key}'),
                                        value: controller.isEnabled(source.key),
                                        onChanged: (value) async {
                                          if (busy.contains(source.key)) return;
                                          setDialogState(
                                              () => busy.add(source.key));
                                          try {
                                            final result = await controller
                                                .setSourceEnabled(
                                                    source, value);
                                            if (dialogContext.mounted &&
                                                result.error) {
                                              showToast(
                                                  message: result
                                                      .errorMessageWithoutNull);
                                            }
                                          } catch (_) {
                                            if (dialogContext.mounted)
                                              showToast(
                                                  message: '切换账号数据失败，请重试');
                                          } finally {
                                            if (dialogContext.mounted)
                                              setDialogState(() =>
                                                  busy.remove(source.key));
                                          }
                                        },
                                      ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('关闭'),
              ),
              FilledButton(
                key: const Key('mcp-login-refresh'),
                onPressed: _ready && busy.isEmpty
                    ? () {
                        Navigator.pop(dialogContext);
                        _controller?.reload();
                      }
                    : null,
                child: const Text('刷新当前页'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('WebView 调试'),
        actions: [
          IconButton(
            tooltip: 'JavaScript 控制台',
            icon: const Icon(Icons.terminal),
            onPressed: _ready ? _jsConsole : null,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: TextField(
              controller: _address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => unawaited(_go()),
              decoration: InputDecoration(
                hintText: 'https://example.com/',
                isDense: true,
                prefixIcon: const Icon(Icons.language, size: 20),
                suffixIcon: IconButton(
                  tooltip: '打开',
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: _go,
                ),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
              tooltip: '后退',
              icon: const Icon(Icons.arrow_back),
              onPressed: _ready
                  ? () async {
                      if (await _controller!.canGoBack()) {
                        await _controller!.goBack();
                      }
                    }
                  : null,
            ),
            IconButton(
              tooltip: '前进',
              icon: const Icon(Icons.arrow_forward),
              onPressed: _ready
                  ? () async {
                      if (await _controller!.canGoForward()) {
                        await _controller!.goForward();
                      }
                    }
                  : null,
            ),
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: _ready ? () => _controller!.reload() : null,
            ),
            const SizedBox(width: 8),
            ActionChip(
              key: const Key('mcp-debug-logged-in-chip'),
              avatar: const Icon(Icons.bug_report, size: 16),
              label: const Text('MCP 可调试此页面'),
              onPressed: () => unawaited(_showLoggedInDialog()),
            ),
          ]),
          const Divider(height: 1),
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: McpSiteCookieController.instance.sessionEpoch,
              builder: (context, epoch, _) => AppWebview(
                key: ValueKey('mcp-debug-webview-$epoch'),
                initialUrl: widget.initialUrl,
                embedded: true,
                showBrowserActions: false,
                onStarted: (controller) {
                  _controller = controller;
                  McpWebViewSession.instance.attach(controller);
                  if (mounted) setState(() {});
                },
                onNavigation: (url) {
                  McpWebViewSession.instance
                      .setPageState(url: url, loading: true);
                  return false;
                },
                onLoadStop: (controller) =>
                    unawaited(_syncPageState(controller)),
                onTitleChange: (title, controller) {
                  McpWebViewSession.instance.setPageState(title: title);
                },
                onClose: () {
                  final controller = _controller;
                  if (controller != null) {
                    McpWebViewSession.instance.detach(controller);
                  }
                  _controller = null;
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    _address.dispose();
    final controller = _controller;
    if (controller != null) {
      McpWebViewSession.instance.detach(controller);
    }
    super.dispose();
  }
}
