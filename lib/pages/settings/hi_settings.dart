part of pica_settings;

class HitomiSettings extends StatefulWidget {
  const HitomiSettings(this.popUp, {super.key});

  final bool popUp;

  @override
  State<HitomiSettings> createState() => _HitomiSettingsState();
}

class _HitomiSettingsState extends State<HitomiSettings> {
  @override
  Widget build(BuildContext context) {
    final controls = <Widget>[
      ListTile(
        leading: const Icon(Icons.dns),
        title: Text("CDN ${"域名".tl}"),
        subtitle: Text(appdata.settings[87]),
        trailing: IconButton(
            onPressed: () => changeDomain(context),
            icon: const Icon(Icons.edit)),
      )
    ];
    if (widget.popUp) {
      return Column(
          children: [ListTile(title: Text('Hitomi'.tl)), ...controls]);
    }
    return _SettingsGroup('Hitomi', controls, sourceKey: 'hitomi');
  }

  void changeDomain(BuildContext context) {
    final FocusNode focusNode = FocusNode();
    var controller = TextEditingController(text: appdata.settings[87]);

    void onFinished() {
      var text = controller.text;
      App.globalBack();
      if (!text.isURL) {
        showToast(message: '域名无效'.tl);
      } else {
        appdata.settings[87] = text;
        appdata.updateSettings();
        setState(() {});
      }
    }

    showDialog(
        context: context,
        builder: (context) {
          focusNode.requestFocus();
          return SimpleDialog(
            title: Text("更改域名".tl),
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                width: 400,
                child: TextField(
                  focusNode: focusNode,
                  decoration: InputDecoration(
                      border: const OutlineInputBorder(), label: Text("域名".tl)),
                  controller: controller,
                  onEditingComplete: onFinished,
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: onFinished, child: Text("完成".tl)),
                  const SizedBox(
                    width: 16,
                  ),
                ],
              )
            ],
          );
        });
  }
}
