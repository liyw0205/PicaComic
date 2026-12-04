part of pica_settings;

class EhSettings extends StatefulWidget {
  const EhSettings(this.popUp, {Key? key}) : super(key: key);
  final bool popUp;

  @override
  State<EhSettings> createState() => _EhSettingsState();
}

class _EhSettingsState extends State<EhSettings> {
  Future<void> _setTagStackEnabled(bool value) async {
    try {
      await EhTagSettings.setStackEnabled(value);
    } catch (error, stackTrace) {
      log('Failed to save tag stack setting: $error\n$stackTrace', 'EH',
          LogLevel.error);
      if (mounted) showToast(message: '保存失败'.tl);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const ListTile(
          title: Text("E-Hentai"),
        ),
        ListTile(
          leading: const Icon(Icons.dns),
          title: Text("画廊站点".tl),
          trailing: Select(
            initialValue: int.parse(appdata.settings[20]),
            width: 150,
            values: const [
              "e-hentai.org",
              "exhentai.org",
            ],
            onChange: (i) {
              appdata.settings[20] = i.toString();
              appdata.updateSettings();
            },
          ),
          //onTap: () => setEhDomain(context),
        ),
        ListTile(
          leading: const Icon(Icons.image),
          title: Text("优先加载原图".tl),
          subtitle: Text("可能导致加载失败".tl),
          trailing: Switch(
            value: appdata.settings[29] == "1",
            onChanged: (b) {
              setState(() {
                appdata.settings[29] = b ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        ValueListenableBuilder(
          valueListenable: EhTagSettings.changes,
          builder: (context, _, __) => ListTile(
            key: const ValueKey("settings-eh-tag-stack"),
            leading: const Icon(Icons.layers_outlined),
            title: Text("点标签时叠加到当前标签".tl),
            subtitle: Text("在标签搜索结果里打开画廊, 再点标签会和搜索里的标签一起搜索, 最多 @n 个"
                .tlParams({"n": "$ehTagStackLimit"})),
            trailing: Switch(
              value: EhTagSettings.stackEnabled,
              onChanged: (value) => unawaited(_setTagStackEnabled(value)),
            ),
            onTap: () =>
                unawaited(_setTagStackEnabled(!EhTagSettings.stackEnabled)),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.notifications_off_outlined),
          title: Text("忽略警告".tl),
          trailing: Switch(
            value: appdata.settings[47] == "1",
            onChanged: (b) {
              setState(() {
                appdata.settings[47] = b ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.notes),
          title: Text("优先显示副标题".tl),
          subtitle: Text("适用于已下载的画廊".tl),
          trailing: Switch(
            value: appdata.settings[78] == "1",
            onChanged: (b) {
              setState(() {
                appdata.settings[78] = b ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.request_page_rounded),
          title: Text("配置文件".tl),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => App.to(context, () => const EhProfileSelectPage()),
        )
      ],
    );
  }
}

class EhProfileSelectPage extends StatefulWidget {
  const EhProfileSelectPage({super.key});

  @override
  State<EhProfileSelectPage> createState() => _EhProfileSelectPageState();
}

class _EhProfileSelectPageState extends State<EhProfileSelectPage> {
  bool loading = true;

  Map<String, String>? profiles;

  String? error;
  Future<void>? _loadFuture;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  void _startLoad() {
    if (!loading || _loadFuture != null) return;
    final generation = ++_loadGeneration;
    late Future<void> task;
    task = () async {
      try {
        final res = await EhNetwork().getProfiles();
        if (!mounted || generation != _loadGeneration) return;
        if (res.error) {
          error = res.errorMessageWithoutNull;
        } else {
          profiles = res.data;
          error = null;
        }
      } catch (e) {
        if (!mounted || generation != _loadGeneration) return;
        error = safeNetworkError(e);
      } finally {
        if (identical(_loadFuture, task)) {
          _loadFuture = null;
        }
        if (mounted && generation == _loadGeneration) {
          setState(() {
            loading = false;
          });
        }
      }
    }();
    _loadFuture = task;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Profile"),
      ),
      body: loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(error!),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            loading = true;
                            error = null;
                          });
                          _startLoad();
                        },
                        child: Text("重试".tl),
                      ),
                    ],
                  ),
                )
              : profiles == null
                  ? const Center(child: Text("Unknown Error"))
                  : buildBody(),
    );
  }

  Widget buildBody() {
    profiles?[""] = "Do not modify";
    var keys = profiles?.keys.toList();
    if (keys != null) {
      keys.sort();
    }
    return ListView.builder(
      itemCount: profiles!.length,
      itemBuilder: (context, index) {
        var key = keys!.elementAt(index);
        var value = profiles![key]!;
        return RadioListTile<String>(
          title: Text(value),
          value: key,
          groupValue: appdata.settings[75],
          onChanged: (value) async {
            setState(() {
              appdata.settings[75] = key;
            });
            appdata.updateSettings();
          },
        );
      },
    );
  }
}
