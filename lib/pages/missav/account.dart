import 'package:flutter/material.dart';
import 'package:pica_comic/network/missav/missav_network.dart';

Future<void> loginMissAv(BuildContext context, MissAvNetwork network) async {
  if (!network.available) return;
  final actions = network.source?.account?.loginActions;
  if (actions?.isNotEmpty == true) await actions!.first.onLogin(context);
}
