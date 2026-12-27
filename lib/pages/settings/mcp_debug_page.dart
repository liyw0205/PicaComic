import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/pages/mcp_webview_page.dart';
import 'package:pica_comic/pages/settings/mcp_debug_logs_page.dart';
import 'package:pica_comic/tools/translations.dart';

class McpDebugSettingsPage extends StatefulWidget {
  const McpDebugSettingsPage({super.key});

  @override
  State<McpDebugSettingsPage> createState() => _McpDebugSettingsPageState();
}

class _McpDebugSettingsPageState extends State<McpDebugSettingsPage> {
  final _token = TextEditingController();
  bool _tokenLoaded = false;
  bool _busy = false;
  bool _obscureToken = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadToken());
  }

  Future<void> _loadToken() async {
    final value = await McpDebugServer.savedToken();
    if (!mounted) return;
    _token.text = value;
    setState(() => _tokenLoaded = true);
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) showToast(message: 'MCP 地址：$value');
  }

  Future<void> _saveToken() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await McpDebugServer.instance.setToken(_token.text);
      if (mounted) {
        _token.text = _token.text.trim();
        showToast(
            message: _token.text.isEmpty ? '已关闭 Token 校验' : 'MCP Token 已更新');
      }
    } catch (error) {
      if (mounted) showToast(message: error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleServer(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      var notificationGranted = true;
      if (enabled) {
        notificationGranted =
            await McpDebugManager.requestNotificationPermission();
      }
      final ok = await McpDebugManager.setEnabled(enabled);
      if (!mounted) return;
      if (!ok) {
        showToast(message: 'MCP 服务启动失败，请检查端口占用或查看日志'.tl);
      } else if (enabled && !notificationGranted) {
        showToast(message: 'MCP 已开启，但通知权限未授予，常驻通知不可见'.tl);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setLan(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await McpDebugManager.setLanEnabled(enabled);
      if (!mounted) return;
      if (!ok) {
        showToast(message: 'MCP 服务重启失败，请查看日志'.tl);
      } else if (enabled) {
        showToast(message: '局域网访问已开启，请仅在可信网络中使用'.tl);
      } else {
        showToast(message: '局域网访问已关闭，仅监听 127.0.0.1'.tl);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final server = McpDebugServer.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('MCP 调试设置')),
      body: ListenableBuilder(
        listenable: server,
        builder: (context, _) {
          final running = server.running;
          final lan = appdata.settings[mcpDebugLanSettingIndex] == '1';
          final address = server.address;
          final localHost =
              running ? server.bindHost ?? '127.0.0.1' : '127.0.0.1';
          final port = server.port ?? mcpDebugPreferredPort;
          return ListView(
            padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 24),
            children: [
              Card(
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Icon(
                          running ? Icons.circle : Icons.circle_outlined,
                          size: 12,
                          color: running
                              ? Colors.green
                              : Theme.of(context).colorScheme.outline,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(running ? 'MCP 服务运行中' : 'MCP 服务未运行',
                              style: Theme.of(context).textTheme.titleMedium),
                        ),
                        Switch(
                          key: const Key('mcp-debug-page-switch'),
                          value: running,
                          onChanged: _busy
                              ? null
                              : (value) => unawaited(_toggleServer(value)),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      Text('监听地址：$localHost:$port'.tl),
                      const SizedBox(height: 12),
                      Text(running ? '本机 MCP 地址'.tl : 'MCP 地址（开启后生成）'.tl,
                          style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(height: 6),
                      InkWell(
                        key: const Key('mcp-debug-address'),
                        onLongPress:
                            address == null ? null : () => _copy(address),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: SelectableText(
                            address ?? '—',
                            style: const TextStyle(
                                fontFamily: 'monospace', fontSize: 12),
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton.icon(
                            onPressed:
                                address == null ? null : () => _copy(address),
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('复制本机地址'),
                          ),
                          Text(
                            address == null
                                ? '未开启服务也可进入本页配置 Token'
                                : (server.tokenRequired
                                    ? '已启用 Token 校验'
                                    : '当前未启用 Token 校验'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      if (!running && server.error != null) ...[
                        const SizedBox(height: 8),
                        Text('启动失败：${server.error}'.tl,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error)),
                      ],
                    ],
                  ),
                ),
              ),
              Card(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('访问 Token'.tl,
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 6),
                      Text('留空表示不使用 Token；修改后立即生效。'.tl,
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 12),
                      if (_tokenLoaded)
                        TextField(
                          key: const Key('mcp-debug-token-field'),
                          controller: _token,
                          obscureText: _obscureToken,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => unawaited(_saveToken()),
                          decoration: InputDecoration(
                            hintText: '留空不使用 Token',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _obscureToken ? '显示 Token' : '隐藏 Token',
                              icon: Icon(_obscureToken
                                  ? Icons.visibility
                                  : Icons.visibility_off),
                              onPressed: () => setState(
                                  () => _obscureToken = !_obscureToken),
                            ),
                          ),
                        )
                      else
                        const LinearProgressIndicator(),
                      const SizedBox(height: 10),
                      Row(children: [
                        FilledButton(
                          key: const Key('mcp-debug-token-save'),
                          onPressed: _busy || !_tokenLoaded
                              ? null
                              : () => unawaited(_saveToken()),
                          child: const Text('保存 Token'),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: _busy || !_tokenLoaded
                              ? null
                              : () {
                                  _token.clear();
                                  unawaited(_saveToken());
                                },
                          child: const Text('清空并使用无 Token'),
                        ),
                      ]),
                    ],
                  ),
                ),
              ),
              Card(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Column(children: [
                  SwitchListTile(
                    key: const Key('mcp-debug-lan-switch'),
                    secondary: const Icon(Icons.lan),
                    title: const Text('允许局域网访问'),
                    subtitle: Text(lan
                        ? '当前监听 0.0.0.0，仅建议在可信网络中使用'.tl
                        : '当前仅监听 127.0.0.1；开启后监听 0.0.0.0'.tl),
                    value: lan,
                    onChanged: _busy ? null : _setLan,
                  ),
                  if (lan)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: server.lanAddresses.isEmpty
                          ? Align(
                              alignment: Alignment.centerLeft,
                              child: Text('当前没有可用的局域网 IPv4 地址'.tl),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('当前局域网地址（长按复制）'.tl,
                                    style:
                                        Theme.of(context).textTheme.labelLarge),
                                const SizedBox(height: 6),
                                for (final value in server.lanAddresses)
                                  InkWell(
                                    key: ValueKey('mcp-lan-$value'),
                                    onLongPress: () => _copy(value),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 8),
                                      child: Row(children: [
                                        const Icon(Icons.link, size: 18),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: SelectableText(
                                            value,
                                            style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 12),
                                          ),
                                        ),
                                      ]),
                                    ),
                                  )
                              ],
                            ),
                    ),
                ]),
              ),
              Card(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Column(children: [
                  ListTile(
                    key: const Key('mcp-debug-open-webview'),
                    leading: const Icon(Icons.language),
                    title: const Text('WebView 网页调试'),
                    subtitle: const Text('默认打开 https://go.mintab.cn'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => unawaited(McpWebViewPage.open()),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('mcp-debug-open-logs'),
                    leading: const Icon(Icons.receipt_long),
                    title: const Text('MCP 请求日志'),
                    subtitle: Text('当前 ${server.logs.length} 条'.tl),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const McpDebugLogsPage())),
                  ),
                ]),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }
}
