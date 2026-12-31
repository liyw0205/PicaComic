import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/network/missav/subtitle_sites.dart';
import 'package:pica_comic/network/missav/subtitle_source.dart';
import 'package:pica_comic/tools/translations.dart';

/// Shows a modal sheet searching enabled third-party subtitle sites for
/// [code] (or [title] fallback) and letting the user pick one result.
///
/// Resolves with a downloaded [MissAvSubtitleFetchResult], or null when the
/// sheet is dismissed or nothing can be downloaded.
Future<MissAvSubtitleFetchResult?> showSubtitleSitePicker(
  BuildContext context, {
  required String code,
  String? title,
  String? target,
  SubtitleSiteSearchService? service,
}) {
  final client = service ?? SubtitleSiteSearchService();
  final token = CancelToken();
  return showModalBottomSheet<MissAvSubtitleFetchResult?>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheetContext) => _SubtitleSitePickerSheet(
      client: client,
      code: code,
      title: title,
      target: target,
      cancelToken: token,
    ),
  ).whenComplete(() => token.cancel('picker closed'));
}

class _SubtitleSitePickerSheet extends StatefulWidget {
  const _SubtitleSitePickerSheet({
    required this.client,
    required this.code,
    required this.title,
    required this.target,
    required this.cancelToken,
  });

  final SubtitleSiteSearchService client;
  final String code;
  final String? title;
  final String? target;
  final CancelToken cancelToken;

  @override
  State<_SubtitleSitePickerSheet> createState() =>
      _SubtitleSitePickerSheetState();
}

class _SubtitleSitePickerSheetState extends State<_SubtitleSitePickerSheet> {
  List<SubtitleSiteCandidate>? _results;
  String? _status;
  String? _downloadingUrl;
  late String? _effectiveCode;

  @override
  void initState() {
    super.initState();
    _effectiveCode = extractSubtitleSearchCode(widget.code, widget.title);
    unawaited(_search());
  }

  Future<void> _search() async {
    final code = _effectiveCode;
    if (code == null) {
      setState(() => _status = '当前视频没有可用的番号查询在线字幕');
      return;
    }
    final settings = SubtitleSiteSettings.fromAppData();
    if (!settings.anySiteEnabled) {
      setState(() => _status = '在线字幕站搜索已关闭，可在「设置 → 浏览 → 视频列表」开启');
      return;
    }
    setState(() {
      _status = '正在搜索第三方字幕站…';
      _results = null;
    });
    final found = await widget.client.search(code,
        target: widget.target,
        settings: settings,
        cancelToken: widget.cancelToken);
    if (!mounted || widget.cancelToken.isCancelled) return;
    setState(() {
      _results = found;
      _status = found.isEmpty ? '第三方字幕站未找到匹配字幕' : null;
    });
  }

  Future<void> _pick(SubtitleSiteCandidate candidate) async {
    if (_downloadingUrl != null) return;
    setState(() {
      _downloadingUrl = candidate.detailUrl + candidate.downloadUrl;
      _status = null;
    });
    final result = await widget.client.download(candidate,
        target: widget.target, cancelToken: widget.cancelToken);
    if (!mounted || widget.cancelToken.isCancelled) return;
    if (result != null) {
      Navigator.of(context).pop(result);
      return;
    }
    setState(() {
      _downloadingUrl = null;
      _status = '该字幕下载失败，可尝试其他候选';
    });
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return SafeArea(
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(children: [
                  Expanded(
                    child: Text('选择字幕站字幕'.tl,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  if (results != null)
                    IconButton(
                      tooltip: '刷新'.tl,
                      icon: const Icon(Icons.refresh, size: 20),
                      onPressed: _downloadingUrl == null
                          ? () => unawaited(_search())
                          : null,
                    ),
                ]),
              ),
              if (_effectiveCode != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(_effectiveCode!,
                      style: Theme.of(context).textTheme.bodySmall),
                ),
              if (_status != null)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                  child: Center(
                    child: Text(_status!,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium),
                  ),
                ),
              if (results == null && _status == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator()),
                ),
              if (results != null && results.isNotEmpty)
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: results.length,
                    itemBuilder: (context, index) {
                      final c = results[index];
                      final busy = _downloadingUrl != null &&
                          _downloadingUrl == c.detailUrl + c.downloadUrl;
                      return ListTile(
                        dense: true,
                        leading: busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.subtitles_outlined),
                        title: Text(c.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            '${c.siteLabel} · ${subtitleSiteLanguageLabel(c.language)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        onTap: busy ? null : () => unawaited(_pick(c)),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
