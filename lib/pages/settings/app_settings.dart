part of pica_settings;

Future<void> findUpdate(BuildContext context) async {
  context.showMessage(message: "正在检查更新".tl);
  final available = await checkUpdate();
  if (!context.mounted) return;
  if (available == true && latestRelease != null) {
    await showReleaseUpdate(context, latestRelease!,
        onBackup: () => exportDataSetting(context));
  } else {
    context.showMessage(message: (available == null ? '网络错误' : '已是最新版本').tl);
  }
}

Future<void> setProxy(BuildContext context) {
  return showDialog(
      context: context, builder: (dialogContext) => const ProxySettingDialog());
}

const _proxyProbeTimeout = Duration(seconds: 8);

class ProxySettingDialog extends StatefulWidget {
  const ProxySettingDialog({super.key, this.configLoader});

  @visibleForTesting
  final Future<AppProxyConfig?> Function()? configLoader;

  @override
  State<ProxySettingDialog> createState() => _ProxySettingDialogState();
}

class _ProxySettingDialogState extends State<ProxySettingDialog> {
  late bool useNetworkProxy;
  var proxyType = 0;
  var fullAddressEdited = false;
  var testingAvailable = false;
  var testingQuality = false;
  var testingSources = false;
  String? sourcesResult;
  String? availableResult;
  String? qualityResult;

  final fullAddressController = TextEditingController();
  final hostController = TextEditingController();
  final portController = TextEditingController();
  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  @override
  void initState() {
    super.initState();
    var currentProxy = appdata.settings[networkProxySettingIndex].trim();
    useNetworkProxy = currentProxy.isNotEmpty && currentProxy != "0";
    var config = AppProxyConfig.tryParse(currentProxy);
    config ??=
        AppProxyConfig.tryParse(appdata.settings[rememberedProxySettingIndex]);
    if (config != null) {
      _applyConfigToFields(config);
    } else if (useNetworkProxy) {
      fullAddressController.text = currentProxy;
    }
  }

  @override
  void dispose() {
    fullAddressController.dispose();
    hostController.dispose();
    portController.dispose();
    usernameController.dispose();
    passwordController.dispose();
    super.dispose();
  }

  String get _scheme => proxyType == 1 ? "socks5" : "http";

  void _applyConfigToFields(AppProxyConfig config) {
    proxyType = config.isSocks5 ? 1 : 0;
    hostController.text = config.host;
    portController.text = config.port.toString();
    usernameController.text = config.username;
    passwordController.text = config.password;
    fullAddressController.text = config.uriString;
  }

  void _rememberConfig(AppProxyConfig? config) {
    if (config != null) {
      appdata.settings[rememberedProxySettingIndex] = config.uriString;
    }
  }

  void _composeFullAddress() {
    fullAddressEdited = false;
    var host = hostController.text.trim();
    var port = portController.text.trim();
    if (host.isEmpty && port.isEmpty) {
      fullAddressController.text = "";
      return;
    }
    var auth = "";
    if (usernameController.text.isNotEmpty ||
        passwordController.text.isNotEmpty) {
      auth = "${Uri.encodeComponent(usernameController.text)}:"
          "${Uri.encodeComponent(passwordController.text)}@";
    }
    fullAddressController.text =
        "$_scheme://$auth$host${port.isEmpty ? "" : ":$port"}";
  }

  AppProxyConfig? _currentConfig() {
    var fullAddress = fullAddressController.text.trim();
    if (fullAddress.isNotEmpty) {
      return AppProxyConfig.tryParse(fullAddress);
    }
    var host = hostController.text.trim();
    var port = int.tryParse(portController.text.trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      return null;
    }
    return AppProxyConfig(
      scheme: _scheme,
      host: host,
      port: port,
      username: usernameController.text,
      password: passwordController.text,
    );
  }

  void _fillFieldsFromFullAddress() {
    var config = AppProxyConfig.tryParse(fullAddressController.text);
    if (config == null) return;
    _applyConfigToFields(config);
  }

  List<MapEntry<String, Uri>> _proxyQualityTargets() {
    return [
      MapEntry(
        "EH",
        Uri.parse(appdata.settings[20] == "0"
            ? "https://e-hentai.org/"
            : "https://exhentai.org/"),
      ),
      MapEntry("NH", Uri.parse("${NhentaiNetwork().baseUrl}/")),
      MapEntry("Hitomi", Uri.https("hitomi.la", "/")),
    ];
  }

  Uri _proxyAvailableTarget() => _proxyQualityTargets().first.value;

  Future<AppProxyConfig?> _testConfig() {
    if (widget.configLoader != null) return widget.configLoader!();
    if (!useNetworkProxy) return getSystemProxyConfig();
    return Future.value(_currentConfig());
  }

  void _showInvalidTestProxy() {
    showToast(message: useNetworkProxy ? "代理地址无效".tl : "未检测到系统代理".tl);
  }

  Future<int?> _measureProxyConnect(AppProxyConfig config) async {
    var stopwatch = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(
        config.connectionHost,
        config.port,
        timeout: const Duration(seconds: 5),
      );
      stopwatch.stop();
      return stopwatch.elapsedMilliseconds;
    } finally {
      socket?.destroy();
    }
  }

  Future<({int? ms, String? error})> _measureProxyRequest(
    AppProxyConfig config,
    Uri url,
  ) async {
    var stopwatch = Stopwatch()..start();
    if (App.isAndroid && await NativeCurlHttpClient.isAvailable) {
      try {
        var response = await NativeCurlHttpClient.fetchUri(
          config,
          url,
          headers: {
            HttpHeaders.userAgentHeader: webUA,
            HttpHeaders.acceptHeader: "*/*",
            HttpHeaders.acceptLanguageHeader: "zh-CN,zh;q=0.9,en;q=0.8",
            HttpHeaders.connectionHeader: "close",
            HttpHeaders.rangeHeader: "bytes=0-0",
          },
          timeout: _proxyProbeTimeout,
        );
        if (response.statusCode >= 200 && response.statusCode < 500) {
          stopwatch.stop();
          var elapsed = stopwatch.elapsedMilliseconds;
          LogManager.addLog(LogLevel.info, "Network",
              "Proxy native test ${url.host}: ${response.statusCode}, ${elapsed}ms");
          return (ms: elapsed, error: null);
        }
        var message = "HTTP ${response.statusCode}";
        LogManager.addLog(LogLevel.warning, "Network",
            "Proxy native test ${url.host}: $message");
        return (ms: null, error: message);
      } catch (e, s) {
        var message = describeNetworkError(e);
        LogManager.addLog(LogLevel.error, "Network",
            "Proxy native test ${url.host} failed\n${safeNetworkError(e)}\n$s");
        return (ms: null, error: message);
      }
    }

    var overrides = ProxyHttpOverrides(config.proxyRule, config);
    var client = overrides.createHttpClient(null);
    try {
      var request =
          await client.getUrl(url).timeout(const Duration(seconds: 8));
      request.headers.set(HttpHeaders.userAgentHeader, webUA);
      request.headers.set(HttpHeaders.acceptHeader, "*/*");
      request.headers
          .set(HttpHeaders.acceptLanguageHeader, "zh-CN,zh;q=0.9,en;q=0.8");
      request.headers.set(HttpHeaders.connectionHeader, "close");
      request.headers.set(HttpHeaders.rangeHeader, "bytes=0-0");
      request.followRedirects = false;
      request.persistentConnection = false;
      var response = await request.close().timeout(const Duration(seconds: 8));
      await response.take(1).drain().timeout(const Duration(seconds: 1));
      if (response.statusCode >= 200 && response.statusCode < 500) {
        stopwatch.stop();
        var elapsed = stopwatch.elapsedMilliseconds;
        LogManager.addLog(LogLevel.info, "Network",
            "Proxy test ${url.host}: ${response.statusCode}, ${elapsed}ms");
        return (ms: elapsed, error: null);
      }
      var message = "HTTP ${response.statusCode}";
      LogManager.addLog(
          LogLevel.warning, "Network", "Proxy test ${url.host}: $message");
      return (ms: null, error: message);
    } catch (e, s) {
      var message = describeNetworkError(e);
      LogManager.addLog(LogLevel.error, "Network",
          "Proxy test ${url.host} failed\n${safeNetworkError(e)}\n$s");
      return (ms: null, error: message);
    } finally {
      client.close(force: true);
    }
  }

  Future<({int statusCode, String body, String? cfMitigated})>
      _fetchSourceViaProxy(AppProxyConfig config, Uri url) async {
    final overrides = ProxyHttpOverrides(config.proxyRule, config);
    final client = overrides.createHttpClient(null);
    try {
      final request =
          await client.getUrl(url).timeout(const Duration(seconds: 8));
      request.headers.set(HttpHeaders.userAgentHeader, webUA);
      request.headers.set(HttpHeaders.acceptHeader, "text/html,*/*");
      request.followRedirects = true;
      final response =
          await request.close().timeout(const Duration(seconds: 8));
      final body = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 5));
      final cf = response.headers.value('cf-mitigated');
      return (statusCode: response.statusCode, body: body, cfMitigated: cf);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _testAllSources() async {
    final config = await _testConfig();
    if (!mounted) return;
    if (config == null) {
      _showInvalidTestProxy();
      return;
    }
    setState(() {
      testingSources = true;
      sourcesResult = null;
    });
    try {
      final results = await NetworkConnectivityProbe.probeAll(
        fetcher: (uri) => _fetchSourceViaProxy(config, uri),
      );
      if (!mounted) return;
      final okCount = results.where((r) => r.isOk).length;
      final summary = results.map((r) {
        final tag = r.status == 'cloudflare'
            ? '盾'
            : (r.isOk ? '${r.milliseconds}ms' : '失败');
        return '${r.name}: $tag';
      }).join('  ');
      setState(() {
        sourcesResult = '$okCount/${results.length} 直连可达（不含 CF 盾）\n$summary';
      });
    } catch (_) {
      if (mounted) setState(() => sourcesResult = '测试失败'.tl);
    } finally {
      if (mounted) setState(() => testingSources = false);
    }
  }

  Future<void> _testAvailable() async {
    var config = await _testConfig();
    if (!mounted) return;
    if (config == null) {
      _showInvalidTestProxy();
      return;
    }
    setState(() {
      testingAvailable = true;
      availableResult = null;
    });
    String result;
    try {
      var connectMs = await _measureProxyConnect(config);
      if (!mounted) return;
      if (connectMs == null) {
        result = "不可用".tl;
      } else {
        var request =
            await _measureProxyRequest(config, _proxyAvailableTarget());
        if (!mounted) return;
        if (request.ms == null) {
          result = "端口可连，请求失败".tl;
          LogManager.addLog(
              LogLevel.warning,
              "Network",
              "Proxy TCP connect succeeded in ${connectMs}ms, "
                  "but HTTP probe failed: ${request.error ?? "unknown"}");
        } else {
          result = "${request.ms} ms";
        }
      }
    } catch (e) {
      result = "不可用".tl;
    }
    if (!mounted) return;
    setState(() {
      availableResult = result;
      testingAvailable = false;
    });
  }

  Future<void> _testQuality() async {
    var config = await _testConfig();
    if (!mounted) return;
    if (config == null) {
      _showInvalidTestProxy();
      return;
    }
    setState(() {
      testingQuality = true;
      qualityResult = null;
    });
    String result;
    try {
      var samples = <int>[];
      var failed = <String>[];
      var failedDetails = <String>[];
      for (var target in _proxyQualityTargets()) {
        var probe = await _measureProxyRequest(config, target.value);
        if (!mounted) return;
        if (probe.ms == null) {
          failed.add(target.key);
          failedDetails.add(
              "${target.key} (${target.value.host}): ${probe.error ?? "unknown"}");
          continue;
        }
        samples.add(probe.ms!);
      }
      if (samples.isEmpty) {
        result = failed.isEmpty ? "不可用".tl : "${"不可用".tl}: ${failed.join(",")}";
      } else {
        var avg = samples.reduce((a, b) => a + b) ~/ samples.length;
        result =
            failed.isEmpty ? "$avg ms" : "部分可用 $avg ms: ${failed.join(",")}";
      }
      if (failedDetails.isNotEmpty) {
        LogManager.addLog(LogLevel.warning, "Network",
            "Proxy quality request failed targets\n${failedDetails.join("\n")}");
      }
    } catch (e) {
      result = "不可用".tl;
    }
    if (!mounted) return;
    setState(() {
      qualityResult = result;
      testingQuality = false;
    });
  }

  Future<void> _save() async {
    var config = _currentConfig();
    _rememberConfig(config);
    if (!useNetworkProxy) {
      appdata.settings[networkProxySettingIndex] = "0";
    } else if (fullAddressController.text.trim().isEmpty) {
      appdata.settings[networkProxySettingIndex] = "";
    } else {
      if (config == null) {
        showToast(message: "代理地址无效".tl);
        return;
      }
      appdata.settings[networkProxySettingIndex] = config.uriString;
    }
    await appdata.updateSettings();
    await setNetworkProxy();
    if (mounted) App.back(context);
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    TextInputType? keyboardType,
    bool obscureText = false,
    void Function(String)? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        obscureText: obscureText,
        readOnly: !useNetworkProxy,
        onChanged: onChanged,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: label,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("设置代理".tl),
      content: SizedBox(
        width: 430,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text("使用网络代理".tl),
                subtitle:
                    Text(useNetworkProxy ? "使用下方代理配置".tl : "使用系统代理，保留配置".tl),
                value: useNetworkProxy,
                onChanged: (value) {
                  setState(() {
                    useNetworkProxy = value;
                  });
                },
              ),
              IgnorePointer(
                ignoring: !useNetworkProxy,
                child: Opacity(
                  opacity: useNetworkProxy ? 1 : 0.55,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<int>(
                        value: proxyType,
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          labelText: "代理类型".tl,
                        ),
                        items: const [
                          DropdownMenuItem(value: 0, child: Text("HTTP")),
                          DropdownMenuItem(value: 1, child: Text("SOCKS5")),
                        ],
                        onChanged: (value) {
                          setState(() {
                            proxyType = value ?? 0;
                            _composeFullAddress();
                          });
                        },
                      ).paddingBottom(10),
                      _buildTextField(
                        controller: hostController,
                        label: "地址".tl,
                        onChanged: (_) => setState(_composeFullAddress),
                      ),
                      _buildTextField(
                        controller: portController,
                        label: "端口".tl,
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(_composeFullAddress),
                      ),
                      _buildTextField(
                        controller: usernameController,
                        label: "用户名".tl,
                        onChanged: (_) => setState(_composeFullAddress),
                      ),
                      _buildTextField(
                        controller: passwordController,
                        label: "密码".tl,
                        obscureText: true,
                        onChanged: (_) => setState(_composeFullAddress),
                      ),
                      _buildTextField(
                        controller: fullAddressController,
                        label: "完整地址".tl,
                        onChanged: (_) {
                          setState(() {
                            fullAddressEdited = true;
                          });
                        },
                      ),
                      Row(
                        children: [
                          const Icon(Icons.info_outline, size: 18),
                          const SizedBox(width: 6),
                          Expanded(child: Text("留空表示禁用网络代理；关闭开关会保留当前配置".tl)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: testingAvailable ? null : _testAvailable,
                      icon: testingAvailable
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.power_settings_new),
                      label: Text(availableResult == null
                          ? "可用测试".tl
                          : "${"可用测试".tl}: $availableResult"),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: testingQuality ? null : _testQuality,
                      icon: testingQuality
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.speed),
                      label: Text(qualityResult == null
                          ? "质量测试".tl
                          : "${"质量测试".tl}: $qualityResult"),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      key: const Key('proxy-source-probe-button'),
                      onPressed: testingSources ? null : _testAllSources,
                      icon: testingSources
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.public),
                      label: Text('各源测速'.tl),
                    ),
                  ],
                ),
              ),
              if (sourcesResult != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(sourcesResult!,
                      style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => App.back(context),
          child: Text("取消".tl),
        ),
        TextButton(
          onPressed: fullAddressEdited
              ? () {
                  setState(() {
                    _fillFieldsFromFullAddress();
                    fullAddressEdited = false;
                  });
                }
              : null,
          child: Text("解析".tl),
        ),
        FilledButton(
          onPressed: _save,
          child: Text("确认".tl),
        ),
      ],
    );
  }
}

Future<void> setDownloadFolder() async {
  if (DownloadManager().downloading.isNotEmpty) {
    showToast(message: "请在下载任务完成后进行操作".tl);
    return;
  }

  if (App.isAndroid) {
    var directories = await getExternalStorageDirectories();
    var paths = List<String>.generate(
        directories?.length ?? 0, (index) => directories?[index].path ?? "");
    var havePermission = await const MethodChannel("pica_comic/settings")
        .invokeMethod("files_check");
    showDialog(
        context: App.globalContext!,
        builder: (context) => SetDownloadFolderDialog(
              paths: paths,
              haveManageFilesPermission: havePermission,
            ));
  } else {
    showDialog(
        context: App.globalContext!,
        builder: (context) => const SetDownloadFolderDialog());
  }
}

class SetDownloadFolderDialog extends StatefulWidget {
  const SetDownloadFolderDialog(
      {this.paths,
      this.haveManageFilesPermission = false,
      this.updatePath,
      Key? key})
      : super(key: key);
  final List<String>? paths;
  final bool haveManageFilesPermission;

  @visibleForTesting
  final Future<String> Function(String path, bool transform)? updatePath;

  @override
  State<SetDownloadFolderDialog> createState() =>
      _SetDownloadFolderDialogState();
}

class _SetDownloadFolderDialogState extends State<SetDownloadFolderDialog> {
  final controller = TextEditingController();
  String current = appdata.settings[22];
  bool transform = true;
  bool _saving = false;

  Future<void> _submit(String newPath) async {
    if (_saving) return;
    if (appdata.settings[22] == newPath) {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
      return;
    }

    final oldPath = appdata.settings[22];
    final shouldTransform = transform;
    setState(() {
      _saving = true;
    });
    appdata.settings[22] = newPath;
    try {
      if (shouldTransform) {
        showToast(message: "正在复制文件".tl);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final res = await (widget.updatePath?.call(newPath, shouldTransform) ??
          downloadManager.updatePath(newPath, transform: shouldTransform));
      if (res != "ok") {
        appdata.settings[22] = oldPath;
        if (mounted) showToast(message: res);
        return;
      }

      // The route may have been closed while the directory was migrating.
      // Keep the successful setting change, but do not touch a dead context.
      try {
        await appdata.updateSettings();
      } catch (error) {
        // The directory migration already committed. Do not point the app
        // back at the old root just because the optional sync write failed.
        if (mounted) showToast(message: error.toString());
        return;
      }
      if (!mounted) return;
      hideAllMessages();
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      showToast(message: "更新成功".tl);
    } catch (error) {
      appdata.settings[22] = oldPath;
      if (mounted) showToast(message: error.toString());
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SimpleDialog(
      title: Text("设置下载目录".tl),
      children: [
        if (App.isDesktop || widget.haveManageFilesPermission)
          SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: TextField(
                    controller: controller,
                    decoration: InputDecoration(
                        border: const OutlineInputBorder(),
                        labelText: "路径".tl,
                        hintText: "为空表示使用App数据目录".tl),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: CheckboxListTile(
                    value: transform,
                    onChanged: (b) => setState(() {
                      transform = b!;
                    }),
                    title: Text("转移数据".tl),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.info_outline,
                        size: 18,
                      ),
                      const SizedBox(
                        width: 4,
                      ),
                      Expanded(
                        child: SizedBox(
                          child: Text("如需还原之前的下载, 将路径填写为下载数据的位置, 并取消勾选转移数据".tl),
                        ),
                      )
                    ],
                  ),
                ),
                Center(
                  child: FilledButton(
                    onPressed: _saving
                        ? null
                        : () {
                            if (controller.text == appdata.settings[22]) {
                              return;
                            }
                            var directory = Directory(controller.text);
                            if (directory.existsSync() ||
                                controller.text == "") {
                              unawaited(_submit(controller.text));
                            } else {
                              showToast(message: "目录不存在".tl);
                            }
                          },
                    child: Text("提交".tl),
                  ),
                ),
                const SizedBox(
                  height: 8,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                  child: Text("${"现在的路径为".tl}: ${DownloadManager().path}"),
                )
              ],
            ),
          )
        else
          SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RadioListTile<String>(
                    title: Text("App数据目录".tl),
                    value: "",
                    groupValue: current,
                    onChanged: (value) => setState(() {
                          current = value!;
                        })),
                for (int i = 0; i < widget.paths!.length; i++)
                  RadioListTile<String>(
                      title: Text(widget.paths![i]),
                      value: widget.paths![i],
                      groupValue: current,
                      onChanged: (value) => setState(() {
                            current = value!;
                          })),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: ListTile(
                    title: Text("允许储存权限".tl),
                    subtitle: Text("需要储存权限以选取任意目录".tl),
                    onTap: () {
                      const MethodChannel("pica_comic/settings")
                          .invokeMethod("files");
                      App.globalBack();
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: CheckboxListTile(
                    value: transform,
                    onChanged: (b) => setState(() {
                      transform = b!;
                    }),
                    title: Text("转移数据".tl),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.info_outline,
                        size: 18,
                      ),
                      const SizedBox(
                        width: 2,
                      ),
                      Expanded(
                        child: SizedBox(
                          child: Text("如需还原之前的下载, 将路径填写为下载数据的位置, 并取消勾选转移数据".tl),
                        ),
                      )
                    ],
                  ),
                ),
                SizedBox(
                  height: 60,
                  child: Center(
                    child: FilledButton(
                      child: Text("确认".tl),
                      onPressed:
                          _saving ? null : () => unawaited(_submit(current)),
                    ),
                  ),
                ),
              ],
            ),
          )
      ],
    );
  }
}

void setExplorePages(BuildContext context) {
  showPopUpWidget(App.globalContext!, const SetExplorePages());
}

class SetExplorePages extends StatefulWidget {
  const SetExplorePages({Key? key}) : super(key: key);

  @override
  State<SetExplorePages> createState() => _SetExplorePagesState();
}

class _SetExplorePagesState extends State<SetExplorePages> {
  @override
  void dispose() {
    appdata.updateSettings();
    Future.microtask(() {
      MyApp.updater?.call();
    });
    super.dispose();
  }

  Widget buildItem(String i) {
    Widget removeButton = Padding(
      padding: const EdgeInsets.only(right: 8),
      child: IconButton(
          onPressed: () {
            setState(() {
              var config = appdata.appSettings.explorePages;
              config.remove(i);
              appdata.appSettings.explorePages = config;
            });
          },
          icon: const Icon(Icons.delete)),
    );

    return ListTile(
      title: Text(i.tl),
      key: Key(i),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          removeButton,
          const Icon(Icons.drag_handle),
        ],
      ),
    );
  }

  Widget buildNotShowPageSelector(String i, BuildContext context) {
    var widget = ListTile(title: Text(i.tl), key: Key(i));
    return InkWell(
      child: widget,
      onTap: () {
        App.back(context);
        setState(() {
          appdata.appSettings.explorePages = appdata.appSettings.explorePages
            ..add(i);
        });
      },
    );
  }

  var reorderWidgetKey = UniqueKey();
  var scrollController = ScrollController();
  final _key = GlobalKey();

  @override
  Widget build(BuildContext context) {
    var notShowPages = <String>[];
    var allPages = <String>[];
    for (var source in ComicSource.sources) {
      for (var page in source.explorePages) {
        allPages.add(page.title);
      }
    }
    for (var i in allPages) {
      if (!appdata.appSettings.explorePages.contains(i)) {
        notShowPages.add(i);
      }
    }

    var tiles =
        appdata.appSettings.explorePages.map((e) => buildItem(e)).toList();

    var view = ReorderableBuilder(
      key: reorderWidgetKey,
      scrollController: scrollController,
      longPressDelay: App.isDesktop
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 500),
      dragChildBoxDecoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        boxShadow: const [
          BoxShadow(
              color: Colors.black12,
              blurRadius: 5,
              offset: Offset(0, 2),
              spreadRadius: 2)
        ],
      ),
      onReorder: (reorderFunc) {
        setState(() {
          appdata.appSettings.explorePages =
              List.from(reorderFunc(appdata.appSettings.explorePages));
        });
      },
      children: tiles,
      builder: (children) {
        return GridView(
          key: _key,
          controller: scrollController,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 1,
            mainAxisExtent: 48,
          ),
          children: children,
        );
      },
    );
    return PopUpWidgetScaffold(
      title: "探索页面".tl,
      tailing: [
        if (notShowPages.isNotEmpty)
          IconButton(
            onPressed: () {
              showDialog(
                context: context,
                builder: (context) {
                  return SimpleDialog(
                    title: const Text("Add"),
                    children: notShowPages
                        .map((e) => buildNotShowPageSelector(e, context))
                        .toList(),
                  );
                },
              );
            },
            icon: const Icon(Icons.add),
          )
      ],
      body: view,
    );
  }
}

void clearUserData(BuildContext context) {
  showDialog(
      context: context,
      builder: (context) => AlertDialog(
            title: Text("警告".tl),
            content: Text("此操作无法撤销, 是否继续?".tl),
            actions: [
              TextButton(
                  onPressed: () => App.globalBack(), child: Text("取消".tl)),
              TextButton(
                  onPressed: () async {
                    await clearAppdata();
                    App.offAll(() => const WelcomePage());
                    MyApp.updater?.call();
                  },
                  child: Text("继续".tl)),
            ],
          ));
}

Future<void> exportDataSetting(BuildContext context) async {
  final available = BackupCategory.values.toSet();
  if (!File('${App.dataPath}/page_translation.db').existsSync())
    available.remove(BackupCategory.translations);
  if (!File('${App.dataPath}/$commentSnapshotDatabaseName').existsSync())
    available.remove(BackupCategory.commentSnapshots);
  try {
    final profiles = await TranslationProfiles.load();
    if (profiles?.valid != true) {
      available.remove(BackupCategory.translationCredentials);
    }
    if (profiles?.entries.any(
            (entry) => entry.config.service == TranslationService.script) !=
        true) {
      available.remove(BackupCategory.translationScripts);
    }
  } catch (_) {
    available.remove(BackupCategory.translationCredentials);
    available.remove(BackupCategory.translationScripts);
  }
  if (!context.mounted) return;
  if (!File('${App.dataPath}/cookies.db').existsSync())
    available.remove(BackupCategory.cookies);
  if (!Directory('${App.dataPath}/comic_source').existsSync())
    available.remove(BackupCategory.sources);
  final downloads = DownloadManager().path;
  if (downloads == null || !Directory(downloads).existsSync())
    available.remove(BackupCategory.downloads);
  final selected = await selectBackupCategories(context, available, '选择要备份的数据');
  if (selected == null || !context.mounted) return;
  final progress =
      showLoadingDialog(context, allowCancel: false, barrierDismissible: false);
  try {
    final ok = await runExportData(selected.contains(BackupCategory.downloads),
        categories: selected);
    if (context.mounted) showToast(message: (ok ? '成功导出' : '导出失败').tl);
  } finally {
    progress.close();
  }
}

Future<Set<BackupCategory>?> selectBackupCategories(
    BuildContext context, Set<BackupCategory> available, String title) {
  final selected = available
      .where((category) =>
          !category.sensitive && category != BackupCategory.downloads)
      .toSet();
  return showDialog<Set<BackupCategory>>(
      context: context,
      builder: (_) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
                title: Text(title.tl),
                content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final category
                      in BackupCategory.values.where(available.contains))
                    CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(category.title.tl),
                        value: selected.contains(category),
                        onChanged: (value) => update(() {
                              if (value == true) {
                                selected.add(category);
                              } else {
                                selected.remove(category);
                              }
                            })),
                ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text('取消'.tl)),
                  FilledButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(context, selected),
                      child: Text('继续'.tl)),
                ],
              )));
}

Future<void> importDataSetting(BuildContext context) async {
  final progress =
      showLoadingDialog(context, allowCancel: false, barrierDismissible: false);
  try {
    final result =
        await importDataResult(null, chooseCategories: (available) async {
      if (!context.mounted) return null;
      return selectBackupCategories(context, available, '选择要恢复的数据');
    });
    if (!context.mounted) return;
    if (result == DataImportResult.imported) showToast(message: '成功导入'.tl);
    if (result == DataImportResult.failed) showToast(message: '导入失败'.tl);
  } finally {
    progress.close();
  }
}

Future<void> syncDataSettings(BuildContext context) async {
  final configs = await Webdav.configForSettings() ?? ["", "", "", ""];
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => _WebdavSettingsDialog(initialConfig: configs),
  );
}

class _WebdavSettingsDialog extends StatefulWidget {
  const _WebdavSettingsDialog({required this.initialConfig});

  final List<String> initialConfig;

  @override
  State<_WebdavSettingsDialog> createState() => _WebdavSettingsDialogState();
}

class _WebdavSettingsDialogState extends State<_WebdavSettingsDialog> {
  late final TextEditingController _url =
      TextEditingController(text: widget.initialConfig[0]);
  late final TextEditingController _username =
      TextEditingController(text: widget.initialConfig[1]);
  late final TextEditingController _password =
      TextEditingController(text: widget.initialConfig[2]);
  late final TextEditingController _path =
      TextEditingController(text: widget.initialConfig[3]);
  bool _obscurePassword = true;
  bool _busy = false;
  bool _testing = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    _path.dispose();
    super.dispose();
  }

  InputDecoration _decoration({
    required String label,
    required String hint,
    required IconData icon,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label.tl,
      hintText: hint,
      prefixIcon: Icon(icon, size: 20),
      suffixIcon: suffix,
      filled: true,
      fillColor: Theme.of(context)
          .colorScheme
          .surfaceContainerHighest
          .withOpacity(0.35),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
            color:
                Theme.of(context).colorScheme.outlineVariant.withOpacity(0.6)),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    );
  }

  /// Tests connectivity to the current WebDAV URL with a 10s timeout.
  /// Icon rotates counter-clockwise while testing; result toast is delayed
  /// 1.2s after completion so the user notices the animation result.
  Future<void> _testConnection() async {
    if (_testing || _busy) return;
    final url = _url.text.trim();
    if (url.isEmpty) {
      showToast(message: '请先填写 WebDAV 地址');
      return;
    }
    setState(() => _testing = true);
    final stopwatch = Stopwatch()..start();
    var ok = false;
    try {
      final transport = Webdav.transportFactory(
          [url, _username.text.trim(), _password.text, _path.text.trim()]);
      try {
        await transport.list().timeout(const Duration(seconds: 10));
        ok = true;
      } finally {
        transport.close();
      }
    } catch (_) {
      ok = false;
    }
    final elapsedMs = stopwatch.elapsedMilliseconds;
    // Keep the animation visible briefly, then wait 1.2s before the toast.
    final minSpinRemaining = elapsedMs < 1200 ? (1200 - elapsedMs) : 0;
    if (minSpinRemaining > 0) {
      await Future<void>.delayed(Duration(milliseconds: minSpinRemaining));
    }
    if (mounted) setState(() => _testing = false);
    if (ok) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      showToast(message: '连接成功（${elapsedMs}ms）');
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      showToast(
          message:
              elapsedMs >= 10000 ? '连接超时（10000ms）' : '连接失败（${elapsedMs}ms）');
    }
  }

  Future<bool> _saveOnly() async {
    final url = _url.text.trim();
    final username = _username.text.trim();
    final password = _password.text;
    final path = _path.text.trim();
    if (url.isNotEmpty &&
        !url.startsWith('http://') &&
        !url.startsWith('https://')) {
      setState(() {
        _statusMessage = 'URL 需以 http:// 或 https:// 开头';
        _statusIsError = true;
      });
      return false;
    }
    final saved = await Webdav.saveConfig(
      url: url,
      username: username,
      password: password,
      path: path,
      sync: false,
    );
    if (!mounted) return false;
    setState(() {
      _statusIsError = !saved;
      _statusMessage = saved ? '配置已保存' : '配置保存失败，请重试';
    });
    return saved;
  }

  Future<void> _runAction(_WebdavAction action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    final saved = await _saveOnly();
    if (!mounted || !saved) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (action == _WebdavAction.save) {
      setState(() => _busy = false);
      Navigator.of(context).pop();
      return;
    }
    final url = _url.text.trim();
    if (url.isEmpty) {
      setState(() {
        _busy = false;
        _statusIsError = true;
        _statusMessage = '请填写 WebDAV 地址后再同步';
      });
      return;
    }
    final config =
        '$url;${_username.text.trim()};${_password.text};${_path.text.trim()}';
    final ok = action == _WebdavAction.upload
        ? await Webdav.uploadData(config)
        : await Webdav.downloadData(config);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusIsError = !ok;
      if (ok) {
        _statusMessage =
            action == _WebdavAction.upload ? '已上传到 WebDAV' : '已从 WebDAV 恢复';
      } else {
        _statusMessage = action == _WebdavAction.upload
            ? '上传失败：请检查网络、地址、账号密码或目录权限'
            : '恢复失败：请确认云端已有备份且配置正确';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = _url.text.trim().isNotEmpty;
    return AlertDialog(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      scrollable: true,
      title: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(Icons.cloud_sync_outlined, color: colors.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('WebDAV 数据同步',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              Text(enabled ? '已启用云端同步' : '未配置云端同步',
                  style:
                      TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
            ],
          ),
        ),
        IconButton(
          tooltip: '关闭',
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close),
        ),
      ]),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('webdav-url-field'),
                controller: _url,
                enabled: !_busy && !_testing,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: _decoration(
                  label: 'WebDAV 地址',
                  hint: 'https://example.com/webdav',
                  icon: Icons.link_rounded,
                  suffix: IconButton(
                    key: const Key('webdav-test-button'),
                    tooltip: '测试连接',
                    onPressed: _testing || _busy
                        ? null
                        : () => unawaited(_testConnection()),
                    icon: _testing
                        ? _RotatingCounterClockwise(
                            child: Icon(Icons.bolt_rounded,
                                color: Theme.of(context).colorScheme.primary),
                          )
                        : Icon(Icons.bolt_outlined,
                            color: Theme.of(context).colorScheme.primary),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('webdav-username-field'),
                controller: _username,
                enabled: !_busy && !_testing,
                autocorrect: false,
                decoration: _decoration(
                  label: '用户名',
                  hint: '用户名（可选）',
                  icon: Icons.person_outline_rounded,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('webdav-password-field'),
                controller: _password,
                enabled: !_busy && !_testing,
                obscureText: _obscurePassword,
                decoration: _decoration(
                  label: '密码',
                  hint: '密码或应用专用密码',
                  icon: Icons.lock_outline_rounded,
                  suffix: IconButton(
                    tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                    icon: Icon(_obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('webdav-path-field'),
                controller: _path,
                enabled: !_busy && !_testing,
                autocorrect: false,
                decoration: _decoration(
                  label: '储存路径',
                  hint: '例如 /pica（请确保目录已存在）',
                  icon: Icons.folder_outlined,
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Icon(Icons.info_outline_rounded,
                    size: 15, color: colors.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('将地址留空并保存即可关闭 WebDAV 同步'.tl,
                      style: TextStyle(
                          fontSize: 12, color: colors.onSurfaceVariant)),
                ),
              ]),
              if (_statusMessage != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: _statusIsError
                        ? colors.errorContainer
                        : colors.secondaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(_statusMessage!,
                      style: TextStyle(
                          fontSize: 12,
                          color: _statusIsError
                              ? colors.onErrorContainer
                              : colors.onSecondaryContainer)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('webdav-upload-button'),
                  onPressed:
                      _busy ? null : () => _runAction(_WebdavAction.upload),
                  icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                  label: const Text('上传备份'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('webdav-download-button'),
                  onPressed:
                      _busy ? null : () => _runAction(_WebdavAction.download),
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('下载恢复'),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('webdav-save-button'),
              onPressed: _busy ? null : () => _runAction(_WebdavAction.save),
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('仅保存配置'),
            ),
          ],
        ),
      ],
    );
  }
}

enum _WebdavAction { save, upload, download }

void setCacheLimit() {
  unawaited(showDialog<void>(
    context: App.globalContext!,
    useSafeArea: false,
    builder: (_) => const _CacheLimitDialog(),
  ));
}

class _CacheLimitDialog extends StatefulWidget {
  const _CacheLimitDialog();

  @override
  State<_CacheLimitDialog> createState() => _CacheLimitDialogState();
}

class _CacheLimitDialogState extends State<_CacheLimitDialog> {
  static const _minSize = 16;
  late final _controller =
      TextEditingController(text: appdata.appSettings.cacheLimit.toString());
  bool _saving = false;
  String? _error;

  int? get _size => int.tryParse(_controller.text.trim(), radix: 10);

  String? _validationError() {
    final size = _size;
    if (size == null) return "输入的数字不正确".tl;
    if (size < _minSize) return "${"不能小于".tl} $_minSize MB";
    return null;
  }

  Future<void> _save() async {
    if (_saving) return;
    final error = _validationError();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final size = _size!;
    final data = appdata;
    final previousSize = data.appSettings.cacheLimit;
    setState(() {
      _saving = true;
      _error = null;
    });
    data.appSettings.cacheLimit = size;
    try {
      await data.writeData();
      if (identical(data, appdata) && appdata.appSettings.cacheLimit == size) {
        CacheManager().setLimitSize(size);
      }
      if (!mounted) return;
      final route = ModalRoute.of(context)!;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else if (route.isActive) {
        navigator.removeRoute(route);
      }
    } catch (error, stack) {
      if (identical(data, appdata) && appdata.appSettings.cacheLimit == size) {
        appdata.appSettings.cacheLimit = previousSize;
      }
      Log.error('Cache',
          'Failed to save cache limit: ${safeNetworkError(error)}\n$stack');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = "保存失败".tl;
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: ContentDialog(
        title: "设置缓存限制".tl,
        content: TextField(
          autofocus: true,
          controller: _controller,
          enabled: !_saving,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() => _error = _validationError()),
          onSubmitted: (_) => unawaited(_save()),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            suffix: const Text("MB"),
            errorText: _error,
          ),
        ).paddingHorizontal(16),
        actions: [
          Button.filled(
            isLoading: _saving,
            disabled: _saving,
            onPressed: () => unawaited(_save()),
            child: Text("确认".tl),
          ),
        ],
      ),
    );
  }
}

class _RotatingCounterClockwise extends StatefulWidget {
  const _RotatingCounterClockwise({required this.child});

  final Widget child;

  @override
  State<_RotatingCounterClockwise> createState() =>
      _RotatingCounterClockwiseState();
}

class _RotatingCounterClockwiseState extends State<_RotatingCounterClockwise>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: Tween<double>(begin: 0, end: -1).animate(_controller),
      child: widget.child,
    );
  }
}
