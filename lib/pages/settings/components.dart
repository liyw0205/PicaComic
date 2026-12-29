part of pica_settings;

class _SourceIcon extends StatelessWidget {
  const _SourceIcon(this.sourceKey);
  final String sourceKey;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.asset('images/source_icons/$sourceKey.png',
            width: 28,
            height: 28,
            errorBuilder: (_, __, ___) => const Icon(Icons.public)),
      );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup(this.title, this.children,
      {this.sourceKey, this.danger = false});
  final String title;
  final List<Widget> children;
  final String? sourceKey;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = danger ? theme.colorScheme.error : theme.colorScheme.primary;
    if (children.isEmpty) return const SizedBox.shrink();
    return Card.outlined(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Semantics(
            header: true,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Row(children: [
                  if (sourceKey != null) ...[
                    _SourceIcon(sourceKey!),
                    const SizedBox(width: 12)
                  ],
                  Expanded(
                      child: Text(title.tl,
                          style: theme.textTheme.titleSmall
                              ?.copyWith(color: color))),
                ]))),
        for (final child in children) ...[
          const Divider(height: 1, indent: 16, endIndent: 16),
          child
        ],
      ]),
    );
  }
}

class SwitchSetting extends StatefulWidget {
  const SwitchSetting(
      {required this.title,
      this.subTitle,
      required this.icon,
      required this.settingsIndex,
      super.key});

  final String title;

  final String? subTitle;

  final Widget icon;

  final int settingsIndex;

  @override
  State<SwitchSetting> createState() => _SwitchSettingState();
}

class _SwitchSettingState extends State<SwitchSetting> {
  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(widget.title),
      subtitle: widget.subTitle == null ? null : Text(widget.subTitle!),
      leading: widget.icon,
      trailing: Switch(
        value: appdata.settings[widget.settingsIndex] == '1',
        onChanged: (value) {
          setState(() {
            appdata.settings[widget.settingsIndex] = value ? '1' : '0';
            appdata.updateSettings();
          });
        },
      ),
    );
  }
}

class NewPageSetting extends StatelessWidget {
  const NewPageSetting(
      {required this.title,
      required this.onTap,
      required this.icon,
      super.key});

  final String title;

  final VoidCallback onTap;

  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: icon,
      title: Text(title),
      onTap: onTap,
      trailing: const Icon(Icons.arrow_right),
    );
  }
}

class SelectSettingWithAppdata extends StatelessWidget {
  const SelectSettingWithAppdata({
    super.key,
    required this.icon,
    required this.title,
    required this.settingsIndex,
    required this.options,
    this.onChanged,
  });

  final Widget icon;

  final String title;

  final int settingsIndex;

  final List<String> options;

  final void Function()? onChanged;

  @override
  Widget build(BuildContext context) {
    return SelectSetting(
      leading: icon,
      title: title,
      values: options,
      onChanged: (i) {
        appdata.settings[settingsIndex] = i.toString();
        appdata.updateSettings();
        onChanged?.call();
      },
      initialValue: int.parse(appdata.settings[settingsIndex]),
    );
  }
}

/// A slider backed by a single string setting entry.
///
/// Dragging only updates the local preview. The value is persisted when the
/// gesture ends (`onChangeEnd`), so a failed or abandoned drag never mutates
/// appdata. `valueMapper` / `settingEncoder` translate between the stored
/// string and the slider's integer range when they differ.
class SliderSettingWithAppdata extends StatefulWidget {
  const SliderSettingWithAppdata({
    super.key,
    required this.icon,
    required this.title,
    required this.settingsIndex,
    required this.min,
    required this.max,
    required this.labelBuilder,
    this.defaultValue,
    this.valueMapper,
    this.settingEncoder,
    this.onChanged,
  });

  final Widget icon;
  final String title;
  final int settingsIndex;
  final int min;
  final int max;
  final String Function(int value) labelBuilder;
  final int? defaultValue;
  final int Function(String setting)? valueMapper;
  final String Function(int value)? settingEncoder;
  final void Function()? onChanged;

  @override
  State<SliderSettingWithAppdata> createState() =>
      _SliderSettingWithAppdataState();
}

class _SliderSettingWithAppdataState extends State<SliderSettingWithAppdata> {
  late int _value;

  @override
  void initState() {
    super.initState();
    _value = _readSetting();
  }

  @override
  void didUpdateWidget(covariant SliderSettingWithAppdata oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsIndex != widget.settingsIndex) {
      _value = _readSetting();
    }
  }

  int _readSetting() {
    final raw = widget.settingsIndex < appdata.settings.length
        ? appdata.settings[widget.settingsIndex]
        : null;
    final parsed = raw == null
        ? null
        : (widget.valueMapper?.call(raw) ?? int.tryParse(raw));
    if (parsed == null || parsed < widget.min || parsed > widget.max) {
      return widget.defaultValue ?? widget.min;
    }
    return parsed;
  }

  void _commit(double value) {
    final intValue = value.round().clamp(widget.min, widget.max);
    setState(() {
      _value = intValue;
    });
    appdata.settings[widget.settingsIndex] =
        (widget.settingEncoder?.call(intValue) ?? intValue.toString());
    appdata.updateSettings();
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.labelBuilder(_value);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: widget.icon,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(widget.title)),
                    const SizedBox(width: 8),
                    Text(label,
                        semanticsLabel: label,
                        style: Theme.of(context).textTheme.labelLarge),
                  ],
                ),
                Semantics(
                  label: widget.title,
                  value: label,
                  child: Slider(
                    value: _value.toDouble(),
                    min: widget.min.toDouble(),
                    max: widget.max.toDouble(),
                    divisions: widget.max - widget.min,
                    label: label,
                    semanticFormatterCallback: (value) =>
                        widget.labelBuilder(value.round()),
                    onChanged: (value) {
                      setState(() {
                        _value = value.round();
                      });
                    },
                    onChangeEnd: _commit,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SelectSetting extends StatelessWidget {
  const SelectSetting({
    super.key,
    required this.leading,
    required this.title,
    required this.values,
    required this.onChanged,
    required this.initialValue,
  });

  final Widget leading;

  final String title;

  final List<String> values;

  final void Function(int i) onChanged;

  final int initialValue;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constrains) {
        bool small = constrains.maxWidth < 400;
        if (small) {
          return _SelectTile(
            icon: leading,
            title: title,
            options: values,
            onChange: onChanged,
            initialValue: initialValue,
          );
        }
        return ListTile(
          leading: leading,
          title: Text(title),
          trailing: Select(
            width: 136,
            initialValue: initialValue,
            onChange: onChanged,
            values: values,
          ),
        );
      },
    );
  }
}

class _SelectTile extends StatefulWidget {
  const _SelectTile({
    required this.icon,
    required this.title,
    required this.initialValue,
    required this.options,
    this.onChange,
  });

  final Widget icon;

  final String title;

  final int initialValue;

  final List<String> options;

  final void Function(int i)? onChange;

  @override
  State<_SelectTile> createState() => _SelectTileState();
}

class _SelectTileState extends State<_SelectTile> {
  var value = -1;

  @override
  void initState() {
    value = widget.initialValue;
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: widget.icon,
      title: Text(widget.title),
      subtitle: Text(value == -1 ? "无".tl : widget.options[value]),
      onTap: showOptions,
      trailing: const Icon(Icons.arrow_drop_down),
    );
  }

  void showOptions() {
    final renderBox = context.findRenderObject() as RenderBox;
    var offset = renderBox.localToGlobal(Offset.zero);
    showMenu<int>(
      context: App.globalContext!,
      initialValue: value == -1 ? null : value,
      position: RelativeRect.fromLTRB(
        offset.dx + renderBox.size.width,
        offset.dy,
        offset.dx + renderBox.size.width,
        offset.dy,
      ),
      color: context.colorScheme.surfaceContainerLowest,
      items: [
        for (int i = 0; i < widget.options.length; i++)
          PopupMenuItem(
            value: i,
            height: 42,
            onTap: () {
              setState(() {
                value = i;
              });
              widget.onChange?.call(i);
            },
            child: Text(widget.options[i]),
          )
      ],
    );
  }
}
