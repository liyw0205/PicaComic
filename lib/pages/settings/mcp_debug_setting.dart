import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/pages/settings/mcp_debug_page.dart';
import 'package:pica_comic/tools/translations.dart';

class McpDebugSetting extends StatefulWidget {
  const McpDebugSetting({super.key});

  @override
  State<McpDebugSetting> createState() => _McpDebugSettingState();
}

class _McpDebugSettingState extends State<McpDebugSetting> {
  bool _busy = false;

  Future<void> _toggle(bool enabled) async {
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

  Future<void> _copy() async {
    final address = McpDebugServer.instance.address;
    if (address == null) return;
    await Clipboard.setData(ClipboardData(text: address));
    if (mounted) showToast(message: 'MCP 地址：$address');
  }

  @override
  Widget build(BuildContext context) {
    final server = McpDebugServer.instance;
    return ListenableBuilder(
      listenable: server,
      builder: (context, _) {
        // Read the live state inside the builder so closing MCP from its own
        // settings page also updates this switch when returning.
        final enabled = server.running;
        final address = server.address;
        final subtitle = enabled
            ? (address == null
                ? (server.error == null ? '正在启动…' : '启动失败：${server.error}').tl
                : '${server.bindHost ?? '127.0.0.1'}:${server.port}'
                        '${server.lanEnabled ? ' · 局域网已开启' : ''}\n'
                        '点击打开 MCP 设置，长按复制本机地址'
                    .tl)
            : '开启后提供本机 MCP 控制与 WebView 网页调试'.tl;
        return ListTile(
          key: const Key('mcp-debug-setting'),
          leading: const Icon(Icons.developer_mode),
          title: const Text('MCP 调试'),
          subtitle: Text(subtitle),
          isThreeLine: enabled && address != null,
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const McpDebugSettingsPage())),
          onLongPress: enabled && address != null ? _copy : null,
          trailing: Switch(
            key: const Key('mcp-debug-switch'),
            value: enabled,
            onChanged: _busy ? null : _toggle,
          ),
        );
      },
    );
  }
}
