import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/eh_network/account_cookies.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/tools/translations.dart';

class CookieManagementView extends StatefulWidget {
  const CookieManagementView({super.key});

  @override
  State<CookieManagementView> createState() => _CookieManagementViewState();
}

class _CookieManagementViewState extends State<CookieManagementView> {
  bool _expanded = false;
  int _revision = 0;

  Future<void> _openPage() async {
    await context.to(() => const CookieManagementPage());
    if (mounted) setState(() => _revision++);
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      title: const Text("cookies"),
      shape: const RoundedRectangleBorder(),
      onExpansionChanged: (value) => setState(() {
        _expanded = value;
        _revision++;
      }),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: "EH Cookie 管理".tl,
            onPressed: _openPage,
            icon: const Icon(Icons.open_in_new),
          ),
          Icon(_expanded ? Icons.expand_less : Icons.expand_more),
        ],
      ),
      children: [
        _CookieControls(key: ValueKey(_revision)),
      ],
    );
  }
}

class CookieManagementPage extends StatelessWidget {
  const CookieManagementPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("EH Cookie 管理".tl,
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: const SingleChildScrollView(child: _CookieControls()),
    );
  }
}

class _CookieControls extends StatefulWidget {
  const _CookieControls({super.key});

  @override
  State<_CookieControls> createState() => _CookieControlsState();
}

class _CookieControlsState extends State<_CookieControls> {
  EhAccountCookies? _manager;
  EhCookieSnapshot? _snapshot;
  String? _error;
  final _visible = <String>{};
  String? _copying;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    try {
      final manager = EhNetwork().createAccountCookieManager();
      final snapshot = manager.read();
      setState(() {
        _manager = manager;
        _snapshot = snapshot;
        _error = null;
        _visible.clear();
      });
    } catch (error) {
      log('Cookie read failed (${error.runtimeType})', 'EH cookies',
          LogLevel.warning);
      setState(() {
        _manager = null;
        _snapshot = null;
        _visible.clear();
        _error =
            error is EhCookieSessionChanged ? "未登录或登录到期".tl : "无法读取 Cookie".tl;
      });
    }
  }

  bool _isCurrent(EhAccountCookies manager, EhCookieSnapshot snapshot) {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return false;
    try {
      return manager.isCurrent(snapshot);
    } catch (_) {
      return false;
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copy(String name) async {
    final manager = _manager!;
    final snapshot = _snapshot!;
    if (!_isCurrent(manager, snapshot)) {
      _reload();
      return;
    }
    setState(() => _copying = name);
    try {
      await Clipboard.setData(ClipboardData(text: snapshot.values[name]!));
      if (_isCurrent(manager, snapshot)) _showMessage("已复制".tl);
    } catch (error) {
      log('Cookie copy failed (${error.runtimeType})', 'EH cookies',
          LogLevel.warning);
      if (_isCurrent(manager, snapshot)) _showMessage("Cookie 复制失败".tl);
    } finally {
      if (mounted) setState(() => _copying = null);
    }
  }

  void _toggleVisible(String name) {
    if (!_isCurrent(_manager!, _snapshot!)) {
      _reload();
      return;
    }
    setState(() {
      if (!_visible.remove(name)) _visible.add(name);
    });
  }

  Future<void> _edit() async {
    final manager = _manager!;
    final snapshot = _snapshot!;
    if (!_isCurrent(manager, snapshot)) {
      _reload();
      return;
    }
    setState(() => _editing = true);
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) => _IgneousDialog(
          manager: manager,
          snapshot: snapshot,
          ownerMounted: () => mounted,
        ),
      );
      if (mounted && saved == true) _reload();
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Widget _field(String name, bool narrow) {
    final value = _snapshot?.values[name] ?? '';
    final revealed = _visible.contains(name);
    final tools = Wrap(children: [
      IconButton(
        key: ValueKey('eh-cookie-show-$name'),
        tooltip: (revealed ? "隐藏" : "显示").tl,
        onPressed: value.isEmpty ? null : () => _toggleVisible(name),
        icon: Icon(revealed ? Icons.visibility_off : Icons.visibility),
      ),
      IconButton(
        key: ValueKey('eh-cookie-copy-$name'),
        tooltip: "复制".tl,
        onPressed: value.isEmpty || _copying != null || _editing
            ? null
            : () => _copy(name),
        icon: _copying == name
            ? const SizedBox(
                width: 20, height: 20, child: CircularProgressIndicator())
            : const Icon(Icons.copy_outlined),
      ),
      if (name == 'igneous')
        IconButton(
          tooltip: "编辑".tl,
          onPressed:
              _snapshot?.hasIdentity != true || _editing || _copying != null
                  ? null
                  : _edit,
          icon: const Icon(Icons.edit_outlined),
        ),
    ]);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (narrow) ...[
            Text(name),
            tools,
          ] else
            Row(children: [Expanded(child: Text(name)), tools]),
          Text(
            value.isEmpty ? "未设置".tl : (revealed ? value : '********'),
            key: ValueKey('eh-cookie-value-$name'),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const Divider(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < 440 ||
          MediaQuery.textScalerOf(context).scale(14) > 20;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(children: [
              Expanded(child: Text(_snapshot?.site.host ?? _error ?? '')),
              IconButton(
                tooltip: "刷新".tl,
                onPressed: _editing || _copying != null ? null : _reload,
                icon: const Icon(Icons.refresh),
              ),
            ]),
          ),
          for (final name in EhAccountCookies.names) _field(name, narrow),
        ],
      );
    });
  }
}

class _IgneousDialog extends StatefulWidget {
  const _IgneousDialog({
    required this.manager,
    required this.snapshot,
    required this.ownerMounted,
  });

  final EhAccountCookies manager;
  final EhCookieSnapshot snapshot;
  final bool Function() ownerMounted;

  @override
  State<_IgneousDialog> createState() => _IgneousDialogState();
}

class _IgneousDialogState extends State<_IgneousDialog> {
  late final _controller =
      TextEditingController(text: widget.snapshot.values['igneous']);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.manager.saveIgneous(
        widget.snapshot,
        _controller.text,
        canCommit: () =>
            mounted &&
            widget.ownerMounted() &&
            ModalRoute.of(context)?.isCurrent != false,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent != false) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      log('Cookie save failed (${error.runtimeType})', 'EH cookies',
          LogLevel.warning);
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error is EhCookieSessionChanged
              ? "账号状态已变化，请重新打开".tl
              : "Cookie 保存失败，原值未改变".tl;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('igneous'),
      content: TextField(
        controller: _controller,
        enabled: !_saving,
        maxLength: 4096,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(errorText: _error, errorMaxLines: 4),
        onChanged: (_) => setState(() => _error = null),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text("取消".tl),
        ),
        TextButton(
          onPressed:
              _saving || !EhAccountCookies.isValidIgneous(_controller.text)
                  ? null
                  : _save,
          child: Text(_saving ? "保存中".tl : "确定".tl),
        ),
      ],
    );
  }
}
