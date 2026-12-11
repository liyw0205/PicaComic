import 'package:flutter/material.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/network/missav/models.dart';

/// MissAV serves the player and its account controls from the same page. A
/// first-party web view keeps Cloudflare, login cookies and the site's video
/// player in one supported browser context instead of trying to reimplement
/// those moving parts in the app.
class MissAvVideoPage extends StatelessWidget {
  const MissAvVideoPage({required this.id, this.cover, super.key});

  final String id;
  final String? cover;

  @override
  Widget build(BuildContext context) {
    return AppWebview(initialUrl: MissAvVideoUrl.urlFor(id));
  }
}
