import 'package:flutter/material.dart';
import 'package:pica_comic/network/missav/missav_network.dart';

class MissAvLanguageButton extends StatelessWidget {
  const MissAvLanguageButton(
      {required this.network, required this.onChanged, super.key});
  final MissAvNetwork network;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: '站点语言',
        icon: const Icon(Icons.language),
        initialValue: network.language,
        onSelected: onChanged,
        itemBuilder: (_) => [
          for (final entry in MissAvSite.languages.entries)
            CheckedPopupMenuItem(
                value: entry.key,
                checked: network.language == entry.key,
                child: Text(entry.value)),
        ],
      );
}
