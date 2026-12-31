import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';

import 'detail_adapter.dart';

class MissAvVideoPage extends StatefulWidget {
  const MissAvVideoPage(
      {required this.id,
      this.cover,
      this.previewUrl,
      this.previewMimeType,
      this.network,
      this.downloaded,
      super.key});
  final String id;
  final String? cover, previewUrl, previewMimeType;
  final MissAvNetwork? network;
  final MissAvDownloadedVideo? downloaded;

  @override
  State<MissAvVideoPage> createState() => _MissAvVideoPageState();
}

class _MissAvVideoPageState extends State<MissAvVideoPage> {
  late final MissAvDetailAdapter _adapter = MissAvDetailAdapter(
    id: widget.id,
    network: widget.network ?? MissAvNetwork(),
    cover: widget.cover,
    previewUrl: widget.previewUrl,
    previewMimeType: widget.previewMimeType,
    downloaded: widget.downloaded,
  )..start();

  @override
  void dispose() {
    _adapter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CloudflareScopeMarker.sources(
        {missavKey},
        child: VideoDetailShellPage<MissAvVideo, MissAvVideoBrief>(
          id: widget.id,
          cover: widget.cover,
          adapter: _adapter,
        ),
      );
}
