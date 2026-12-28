part of pica_settings;

class NetworkSettings extends StatefulWidget {
  const NetworkSettings({super.key});

  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  String _formatProxyConfig(AppProxyConfig config) =>
      "${config.isSocks5 ? "SOCKS5" : "HTTP"} ${config.hostPort}";

  String _rememberedProxyText() {
    var config =
        AppProxyConfig.tryParse(appdata.settings[rememberedProxySettingIndex]);
    return config == null ? "" : " · ${"已记住".tl} ${_formatProxyConfig(config)}";
  }

  String _proxySubtitle() {
    var currentProxy = appdata.settings[networkProxySettingIndex].trim();
    if (currentProxy == "0") return "${"使用系统代理".tl}${_rememberedProxyText()}";
    if (currentProxy.isEmpty) return "${"禁用".tl}${_rememberedProxyText()}";
    var config = AppProxyConfig.tryParse(currentProxy);
    if (config == null) return currentProxy;
    return _formatProxyConfig(config);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SettingsGroup(
          '网络代理',
          [
            ListTile(
              leading: const Icon(Icons.network_ping),
              title: Text("设置代理".tl),
              subtitle: Text(_proxySubtitle()),
              trailing: const Icon(
                Icons.arrow_right,
              ),
              onTap: () {
                setProxy(context).then((_) {
                  if (mounted) setState(() {});
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.vpn_key),
              title: Text("VPN自动切换".tl),
              subtitle: Text("检测到 VPN 时自动关闭代理，断开后恢复".tl),
              trailing: Switch(
                value: appdata.settings[vpnAutoSwitchSettingIndex] == "1",
                onChanged: (value) {
                  setState(() {
                    appdata.settings[vpnAutoSwitchSettingIndex] =
                        value ? "1" : "0";
                  });
                  unawaited(_persistVpnSetting());
                },
              ),
            ),
          ],
        ),
        _SettingsGroup(
          '域名映射',
          [
            ListTile(
              leading: const Icon(Icons.dns),
              title: Text("启用".tl),
              subtitle: Text("Hosts 功能已不再受支持".tl),
              trailing: Switch(
                value: appdata.settings[58] == "1",
                onChanged: (value) {
                  setState(() {
                    appdata.settings[58] = value ? "1" : "0";
                  });
                  unawaited(_persistHostsSetting(value));
                },
              ),
            ),
            ListTile(
              leading: const Icon(Icons.rule),
              title: Text("规则".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () {
                App.globalTo(() => const EditRuleView());
              },
            ),
          ],
        ),
        _SettingsGroup(
          '诊断与调试',
          [
            ListTile(
              key: const Key('source-health-entry'),
              leading: const Icon(Icons.monitor_heart_outlined),
              title: Text("源健康自检".tl),
              subtitle: Text("一键检测各源可达性、Cloudflare 验证与解析状态".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const SourceHealthPanel())),
            ),
            ListTile(
              leading: const Icon(Icons.bug_report),
              title: Text('应用日志'.tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => context.to(() => const LogsPage()),
            ),
            const McpDebugSetting(),
            if (kDebugMode)
              ListTile(
                leading: const Icon(Icons.build_outlined),
                title: Text('开发者工具'.tl),
                onTap: debug,
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _persistVpnSetting() async {
    try {
      await appdata.updateSettings();
      await setNetworkProxy();
    } catch (e) {
      if (mounted) showToast(message: e.toString());
    }
  }

  Future<void> _persistHostsSetting(bool enabled) async {
    try {
      await appdata.updateSettings();
      if (enabled) await HttpProxyServer.reload();
    } catch (e) {
      if (mounted) showToast(message: e.toString());
    }
  }
}

class EditRuleView extends StatefulWidget {
  const EditRuleView({super.key});

  @override
  State<EditRuleView> createState() => _EditRuleViewState();
}

class _EditRuleViewState extends State<EditRuleView> {
  final file = File("${App.dataPath}/rule.json");

  late final TextEditingController controller;
  late final Future<void> _loadFuture;
  bool _disposed = false;
  bool _loaded = false;
  bool _saving = false;
  bool _allowPop = false;
  String? _savedContents;

  @override
  void initState() {
    super.initState();
    controller = TextEditingController();
    _loadFuture = _load();
  }

  Future<void> _load() async {
    await HttpProxyServer.ensureConfigFile();
    final contents = await file.readAsString();
    if (_disposed) return;
    controller.text = contents;
    _savedContents = contents;
    _loaded = true;
  }

  Future<void> _save(String contents) {
    return writeTextFileAtomically(file, contents);
  }

  Future<void> _saveAndReport(String contents) async {
    try {
      await _save(contents);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Network Proxy", "Failed to save rule.json.\n$e\n$s");
    }
  }

  Future<void> _saveBeforePop() async {
    if (_saving) return;
    if (!_loaded) {
      _allowPop = true;
      await _popAfterSaving();
      return;
    }

    final contents = controller.text;
    setState(() => _saving = true);
    try {
      await _save(contents);
      _savedContents = contents;
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Network Proxy", "Failed to save rule.json.\n$e\n$s");
      if (mounted) {
        setState(() => _saving = false);
        showToast(message: "保存规则失败".tl);
      }
      return;
    }

    if (!mounted) return;
    _allowPop = true;
    await _popAfterSaving();
  }

  Future<void> _popAfterSaving() async {
    if (!mounted) return;
    setState(() {});
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_loaded && controller.text != _savedContents) {
      // dispose cannot be async, but the captured text is independent of the
      // controller and the write helper preserves the previous valid file.
      unawaited(_saveAndReport(controller.text));
    }
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
        canPop: _allowPop,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_saveBeforePop());
        },
        child: Scaffold(
            appBar: AppBar(
              title: const Text("rule.json"),
            ),
            body: FutureBuilder<void>(
                future: _loadFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(child: Text(snapshot.error.toString()));
                  }
                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                        8, 0, 8, MediaQuery.of(context).padding.bottom),
                    child: TextField(
                      keyboardType: TextInputType.multiline,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      decoration:
                          const InputDecoration(border: InputBorder.none),
                      readOnly: _saving,
                      controller: controller,
                    ),
                  );
                })));
  }
}
