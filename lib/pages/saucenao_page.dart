import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../foundation/app.dart';
import '../foundation/saucenao_search.dart';
import '../network/saucenao.dart';
import '../tools/app_links.dart';
import '../tools/translations.dart';
import 'webview.dart';

enum _InputMode { image, url }

Future<XFile?> _pickSauceNaoImage() {
  if (App.isMobile) {
    return ImagePicker().pickImage(source: ImageSource.gallery);
  }
  return openFile(acceptedTypeGroups: const [
    XTypeGroup(
        label: 'Images', extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp']),
  ]);
}

Future<void> _openSauceNaoResult(Uri uri) async {
  final safe = SauceNaoUrl.parse(uri.toString()).uri;
  if (canHandle(safe.toString()) &&
      handleAppLinks(safe, showMessageWhenError: false)) {
    return;
  }
  if (!await launchUrl(safe, mode: LaunchMode.externalApplication)) {
    throw StateError('Link unavailable');
  }
}

Future<void> _openSauceNaoWebsite(BuildContext context) async {
  if (App.isMobile || App.isMacOS) {
    context.to(() => AppWebview(
          initialUrl: 'https://saucenao.com/',
          onNavigation: (url) =>
              handleAppLinks(Uri.parse(url), showMessageWhenError: false),
        ));
  } else {
    final webview = DesktopWebview(
      initialUrl: 'https://saucenao.com/',
      onNavigation: (url, view) {
        if (handleAppLinks(Uri.parse(url), showMessageWhenError: false)) {
          Future.microtask(() => view.close());
        }
      },
    );
    await webview.open();
  }
}

class SauceNaoPage extends StatefulWidget {
  const SauceNaoPage(
      {super.key,
      this.controller,
      this.pickImage,
      this.openResult,
      this.openWebsite});

  /// The page owns this controller, including injected instances.
  final SauceNaoSearchController? controller;
  final Future<XFile?> Function()? pickImage;
  final Future<void> Function(Uri)? openResult;
  final Future<void> Function()? openWebsite;

  @override
  State<SauceNaoPage> createState() => _SauceNaoPageState();
}

class _SauceNaoPageState extends State<SauceNaoPage> {
  late final _controller = widget.controller ?? SauceNaoSearchController();
  final _url = TextEditingController();
  _InputMode _mode = _InputMode.image;
  SauceNaoImage? _image;
  SauceNaoError? _inputError;
  bool _picking = false;
  int _inputGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    unawaited(_controller.loadSettings());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _setUrl(String value) {
    _inputGeneration++;
    SauceNaoInput? input;
    SauceNaoError? error;
    if (value.trim().isNotEmpty) {
      try {
        input = SauceNaoUrl.parse(value);
      } on SauceNaoError catch (cause) {
        error = cause;
      }
    }
    setState(() => _inputError = error);
    _controller.setInput(input);
  }

  void _changeMode(_InputMode mode) {
    if (_mode == mode) return;
    _inputGeneration++;
    setState(() {
      _mode = mode;
      _picking = false;
      _inputError = null;
    });
    if (mode == _InputMode.url) {
      _setUrl(_url.text);
    } else {
      _controller.setInput(_image);
    }
  }

  Future<void> _pick() async {
    final generation = ++_inputGeneration;
    _controller.cancel();
    setState(() {
      _picking = true;
      _inputError = null;
    });
    bool current() =>
        mounted && generation == _inputGeneration && _mode == _InputMode.image;
    try {
      final file = await (widget.pickImage ?? _pickSauceNaoImage)();
      if (!current() || file == null) return;
      final image = await SauceNaoImage.fromFile(file);
      if (!current()) return;
      setState(() => _image = image);
      _controller.setInput(image);
    } catch (cause) {
      if (current()) {
        setState(() => _inputError = cause is SauceNaoError
            ? cause
            : const SauceNaoError(SauceNaoFailure.invalidImage));
      }
    } finally {
      if (current()) setState(() => _picking = false);
    }
  }

  void _clear() {
    _inputGeneration++;
    setState(() {
      _image = null;
      _picking = false;
      _inputError = null;
    });
    _controller.setInput(null);
  }

  Future<void> _paste() async {
    final generation = _inputGeneration;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted ||
          generation != _inputGeneration ||
          _mode != _InputMode.url ||
          data?.text == null) return;
      _url.text = data!.text!;
      _setUrl(_url.text);
    } catch (_) {
      if (mounted && generation == _inputGeneration) {
        _message('无法读取剪贴板'.tl);
      }
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(Uri uri) async {
    try {
      await (widget.openResult ?? _openSauceNaoResult)(uri);
    } catch (_) {
      if (mounted) _message('链接打开失败'.tl);
    }
  }

  Future<void> _website() async {
    try {
      if (widget.openWebsite != null) {
        await widget.openWebsite!();
      } else {
        await _openSauceNaoWebsite(context);
      }
    } catch (_) {
      if (mounted) _message('链接打开失败'.tl);
    }
  }

  Future<void> _settings() => showDialog<void>(
      context: context,
      builder: (_) => _SauceNaoSettingsDialog(controller: _controller));

  @override
  void dispose() {
    _inputGeneration++;
    _controller.removeListener(_changed);
    _controller.dispose();
    _url.dispose();
    super.dispose();
  }

  Widget _input() => Padding(
        padding: const EdgeInsets.all(16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<_InputMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                  value: _InputMode.image,
                  icon: const Icon(Icons.image_outlined),
                  label: Text('图片'.tl)),
              ButtonSegment(
                  value: _InputMode.url,
                  icon: const Icon(Icons.link),
                  label: Text('链接'.tl)),
            ],
            selected: {_mode},
            onSelectionChanged: (value) => _changeMode(value.single),
          ),
          const SizedBox(height: 16),
          if (_mode == _InputMode.image) ...[
            Center(
                child: SizedBox(
                    width: 128,
                    height: 128,
                    child: _picking
                        ? const Center(
                            child: CircularProgressIndicator(
                                key: ValueKey('sauce_reading_image')))
                        : _image == null
                            ? const Icon(Icons.image_outlined, size: 48)
                            : Image.memory(_image!.preview,
                                fit: BoxFit.contain))),
            if (_image != null)
              Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(_image!.name,
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
            Row(children: [
              Expanded(
                  child: OutlinedButton.icon(
                      key: const ValueKey('sauce_pick'),
                      onPressed: _picking ? null : _pick,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: Text('选择图片'.tl))),
              const SizedBox(width: 8),
              IconButton(
                  key: const ValueKey('sauce_clear'),
                  tooltip: '移除图片'.tl,
                  onPressed: _image != null || _picking ? _clear : null,
                  icon: const Icon(Icons.close)),
            ]),
          ] else
            TextField(
                key: const ValueKey('sauce_url'),
                controller: _url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                maxLines: 3,
                minLines: 1,
                onChanged: _setUrl,
                decoration: InputDecoration(
                    labelText: '图片地址'.tl,
                    suffixIcon: IconButton(
                        tooltip: '粘贴'.tl,
                        onPressed: _paste,
                        icon: const Icon(Icons.content_paste)))),
          if (_inputError != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_inputError!.message.tl,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
          if (_controller.settingsError != null)
            Row(children: [
              Expanded(child: Text(_controller.settingsError!.message.tl)),
              IconButton(
                  tooltip: '重新读取配置'.tl,
                  onPressed: _controller.settingsBusy
                      ? null
                      : _controller.loadSettings,
                  icon: const Icon(Icons.refresh)),
            ]),
          const SizedBox(height: 16),
          FilledButton.icon(
              key: const ValueKey('sauce_search'),
              onPressed: _controller.searching
                  ? () => _controller.cancel(stopped: true)
                  : _controller.input != null &&
                          _controller.settingsReady &&
                          !_controller.settingsBusy &&
                          !_picking
                      ? _controller.search
                      : null,
              icon: Icon(_controller.searching ? Icons.stop : Icons.search),
              label: Text((_controller.searching
                      ? '停止搜索'
                      : _controller.phase == SauceNaoSearchPhase.failed
                          ? '重试'
                          : '搜索')
                  .tl)),
          const SizedBox(height: 12),
          if (_controller.searching || _controller.settingsBusy)
            LinearProgressIndicator(
                value: (_controller.uploadProgress ?? 1) < 1
                    ? _controller.uploadProgress
                    : null),
          if (_controller.phase == SauceNaoSearchPhase.failed &&
              _controller.error != null)
            Text(_controller.error!.message.tl,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_controller.phase == SauceNaoSearchPhase.stopped)
            Text('已停止搜索'.tl),
          if (_controller.phase == SauceNaoSearchPhase.results &&
              _controller.results.isEmpty)
            Text('没有找到匹配结果'.tl),
        ]),
      );

  Widget _result(SauceNaoResult item) => Padding(
        padding: const EdgeInsets.all(16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 64,
              height: 90,
              child: item.thumbnail == null
                  ? const Icon(Icons.image_not_supported_outlined)
                  : _SauceNaoThumbnail(
                      key: ValueKey(
                          (_controller.resultGeneration, item.thumbnail)),
                      controller: _controller,
                      uri: item.thumbnail!)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(item.title,
                    style: Theme.of(context).textTheme.titleMedium),
                if (item.similarity != null)
                  Text('${item.similarity!.toStringAsFixed(2)}%'),
                if (item.details.isNotEmpty)
                  Text(item.details,
                      style: Theme.of(context).textTheme.bodySmall),
                for (final link in item.links)
                  Align(
                      alignment: Alignment.centerLeft,
                      child: Tooltip(
                          message: link.toString(),
                          child: TextButton.icon(
                              key: ValueKey('sauce_link_$link'),
                              onPressed: () => _open(link),
                              icon: const Icon(Icons.open_in_new, size: 16),
                              label: Text(link.toString(),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis)))),
              ])),
        ]),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title:
                const FittedBox(fit: BoxFit.scaleDown, child: Text('SauceNAO')),
            actions: [
              IconButton(
                  key: const ValueKey('sauce_config'),
                  tooltip: '搜图设置'.tl,
                  onPressed: _controller.settingsBusy ? null : _settings,
                  icon: const Icon(Icons.tune)),
              IconButton(
                  key: const ValueKey('sauce_website'),
                  tooltip: '网页版'.tl,
                  onPressed: _website,
                  icon: const Icon(Icons.open_in_browser)),
            ]),
        body: Center(
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: CustomScrollView(slivers: [
                  SliverToBoxAdapter(child: _input()),
                  if (_controller.phase == SauceNaoSearchPhase.results)
                    SliverList.builder(
                        itemCount: _controller.results.length,
                        itemBuilder: (_, index) => Column(children: [
                              if (index > 0) const Divider(height: 1),
                              _result(_controller.results[index]),
                            ])),
                ]))),
      );
}

class _SauceNaoThumbnail extends StatefulWidget {
  const _SauceNaoThumbnail(
      {super.key, required this.controller, required this.uri});
  final SauceNaoSearchController controller;
  final Uri uri;
  @override
  State<_SauceNaoThumbnail> createState() => _SauceNaoThumbnailState();
}

class _SauceNaoThumbnailState extends State<_SauceNaoThumbnail> {
  late Future<Uint8List?> _future = widget.controller.thumbnail(widget.uri);
  @override
  void didUpdateWidget(covariant _SauceNaoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri ||
        oldWidget.controller != widget.controller) {
      _future = widget.controller.thumbnail(widget.uri);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
      future: _future,
      builder: (_, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2)));
        }
        if (snapshot.data == null) {
          return IconButton(
              tooltip: '重新加载缩略图'.tl,
              onPressed: () => setState(() => _future =
                  widget.controller.thumbnail(widget.uri, retry: true)),
              icon: const Icon(Icons.broken_image_outlined));
        }
        return Image.memory(snapshot.data!,
            fit: BoxFit.contain,
            errorBuilder: (_, error, stack) =>
                const Icon(Icons.broken_image_outlined));
      });
}

class _SauceNaoSettingsDialog extends StatefulWidget {
  const _SauceNaoSettingsDialog({required this.controller});
  final SauceNaoSearchController controller;
  @override
  State<_SauceNaoSettingsDialog> createState() =>
      _SauceNaoSettingsDialogState();
}

class _SauceNaoSettingsDialogState extends State<_SauceNaoSettingsDialog> {
  late final _key =
      TextEditingController(text: widget.controller.config.apiKey);
  late final _selected = widget.controller.config.databases.toSet();
  String _filter = '';
  bool _obscure = true, _saving = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.controller
        .saveConfig(SauceNaoConfig(apiKey: _key.text, databases: _selected));
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context);
    } else {
      setState(() {
        _saving = false;
        _error = const SauceNaoError(SauceNaoFailure.settings).message.tl;
      });
    }
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !_saving,
      child: AlertDialog(
          scrollable: true,
          title: Text('搜图设置'.tl),
          content: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                    key: const ValueKey('sauce_key'),
                    controller: _key,
                    enabled: !_saving,
                    obscureText: _obscure,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                        labelText: 'API Key',
                        suffixIcon: IconButton(
                            tooltip:
                                (_obscure ? '显示 API Key' : '隐藏 API Key').tl,
                            onPressed: _saving
                                ? null
                                : () => setState(() => _obscure = !_obscure),
                            icon: Icon(_obscure
                                ? Icons.visibility
                                : Icons.visibility_off)))),
                const SizedBox(height: 12),
                TextField(
                    key: const ValueKey('sauce_database_filter'),
                    enabled: !_saving,
                    onChanged: (value) =>
                        setState(() => _filter = value.toLowerCase().trim()),
                    decoration: InputDecoration(
                        labelText: '搜索数据库'.tl,
                        prefixIcon: const Icon(Icons.search))),
                CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('全部数据库'.tl),
                    value: _selected.isEmpty,
                    onChanged: _saving
                        ? null
                        : (all) => setState(() {
                              if (all == true) {
                                _selected.clear();
                              } else {
                                _selected.add(5);
                              }
                            })),
                SizedBox(
                    height: 180,
                    child: ListView(children: [
                      for (final entry in sauceNaoDatabases.entries)
                        if (entry.value.toLowerCase().contains(_filter))
                          CheckboxListTile(
                              key: ValueKey('sauce_database_${entry.key}'),
                              contentPadding: EdgeInsets.zero,
                              title: Text(entry.value),
                              value: _selected.contains(entry.key),
                              onChanged: _saving
                                  ? null
                                  : (selected) => setState(() {
                                        if (selected == true) {
                                          _selected.add(entry.key);
                                        } else {
                                          _selected.remove(entry.key);
                                        }
                                      })),
                    ])),
                if (_error != null)
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ])),
          actions: [
            TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: Text('取消'.tl)),
            FilledButton.icon(
                key: const ValueKey('sauce_save_config'),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text((_saving ? '保存中' : '保存').tl)),
          ]));
}
