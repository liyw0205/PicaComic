part of pica_settings;

class NhSettings extends StatefulWidget {
  const NhSettings(this.popUp, {super.key});

  final bool popUp;

  @override
  State<NhSettings> createState() => _NhSettingsState();
}

class _NhSettingsState extends State<NhSettings> {
  Future<void> editDefaultExcludes() async {
    final initialValue = NhentaiTagSettings.defaultExcludes.toQuery();
    var value = initialValue;
    String? error;
    var saving = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('默认排除标签'.tl),
          content: TextFormField(
            initialValue: initialValue,
            onChanged: (text) => value = text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            enabled: !saving,
            decoration: InputDecoration(
              hintText: '-tag:"yaoi" -artist:"name"',
              errorText: error,
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: Text('取消'.tl),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      final query = NhentaiTagQuery.parse(value.trim());
                      if (query.text.isNotEmpty) {
                        setDialogState(() => error = '标签格式无效'.tl);
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        error = null;
                      });
                      try {
                        await NhentaiTagSettings.setDefaultExcludes(
                            query.terms);
                        if (context.mounted) Navigator.pop(context);
                      } catch (_) {
                        if (context.mounted) {
                          setDialogState(() {
                            saving = false;
                            error = '保存失败'.tl;
                          });
                        }
                      }
                    },
              child: Text('确认'.tl),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controls = <Widget>[
      ValueListenableBuilder(
        valueListenable: NhentaiTagSettings.changes,
        builder: (context, _, __) => SwitchListTile(
          key: const ValueKey("settings-nh-tag-stack"),
          secondary: const Icon(Icons.layers_outlined),
          title: Text('点标签时叠加到当前标签'.tl),
          value: NhentaiTagSettings.stackEnabled,
          onChanged: NhentaiTagSettings.setStackEnabled,
        ),
      ),
      ValueListenableBuilder(
        valueListenable: NhentaiTagSettings.changes,
        builder: (context, _, __) => ListTile(
          leading: const Icon(Icons.filter_alt_off_outlined),
          title: Text('默认排除标签'.tl),
          subtitle: NhentaiTagSettings.defaultExcludes.isEmpty
              ? null
              : Text(NhentaiTagSettings.defaultExcludes.toQuery(),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.edit_outlined),
          onTap: editDefaultExcludes,
        ),
      ),
    ];
    if (widget.popUp) {
      return Column(
          children: [ListTile(title: Text('nhentai'.tl)), ...controls]);
    }
    return _SettingsGroup('nhentai', controls, sourceKey: 'nhentai');
  }
}
