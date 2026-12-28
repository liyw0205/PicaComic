part of "components.dart";

void hideAllMessages() {
  _OverlayWidgetState.removeAll();
}

void showToast({required String message, Widget? icon, Widget? trailing}) {
  final hint = loginErrorHint(message);
  var newEntry = OverlayEntry(
      builder: (context) => _ToastOverlay(
            message: hint ?? message,
            icon: icon,
            trailing:
                trailing ?? (hint == null ? null : const _AccountsButton()),
          ));

  _OverlayWidgetState.addOverlay(newEntry);

  Timer(Duration(seconds: hint == null ? 2 : 6),
      () => _OverlayWidgetState.remove(newEntry));
}

class _ToastOverlay extends StatelessWidget {
  const _ToastOverlay({required this.message, this.icon, this.trailing});

  final String message;

  final Widget? icon;

  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      bottom: 24 + MediaQuery.of(context).viewInsets.bottom,
      left: 0,
      right: 0,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          surfaceTintColor: Theme.of(context).colorScheme.surfaceTint,
          borderRadius: BorderRadius.circular(12),
          elevation: 2,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) icon!.paddingRight(8),
                Flexible(
                    child: Text(
                  message,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w500),
                )),
                if (trailing != null) trailing!.paddingLeft(8)
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class OverlayWidget extends StatefulWidget {
  const OverlayWidget(this.child, {super.key});

  final Widget child;

  static void addOverlay(OverlayEntry entry) =>
      _OverlayWidgetState.addOverlay(entry);

  static void removeAll() => _OverlayWidgetState.removeAll();

  @override
  State<OverlayWidget> createState() => _OverlayWidgetState();
}

class _OverlayWidgetState extends State<OverlayWidget> {
  static var overlayKey = GlobalKey<OverlayState>();

  static var entries = <OverlayEntry>[];

  static void addOverlay(OverlayEntry entry) {
    if (overlayKey.currentState != null) {
      overlayKey.currentState!.insert(entry);
      entries.add(entry);
    }
  }

  static void remove(OverlayEntry entry) {
    if (entries.remove(entry)) {
      entry.remove();
    }
  }

  static void removeAll() {
    for (var entry in entries) {
      entry.remove();
    }
    entries.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Overlay(
      key: overlayKey,
      initialEntries: [
        OverlayEntry(builder: (context) => widget.child),
        OverlayEntry(builder: (context) => const _CloudflareChallengeOverlay()),
      ],
    );
  }
}

/// Small, interactive edge affordance for challenges discovered by background
/// requests.  It occupies only a narrow strip at the right edge and leaves
/// the page body, scrolling, and dialogs untouched until the user taps it.
class _CloudflareChallengeOverlay extends StatefulWidget {
  const _CloudflareChallengeOverlay();

  @override
  State<_CloudflareChallengeOverlay> createState() =>
      _CloudflareChallengeOverlayState();
}

class _CloudflareChallengeOverlayState
    extends State<_CloudflareChallengeOverlay> {
  int _page = 0;
  String _signature = '';

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: CloudflareChallengeCenter.instance,
      builder: (context, _) {
        final center = CloudflareChallengeCenter.instance;
        final items = center.visiblePending;
        if (items.isEmpty || center.opening) return const SizedBox.shrink();
        final signature = items.map((item) => item.key).join('|');
        if (signature != _signature) {
          _signature = signature;
          _page = 0;
        }
        final media = MediaQuery.of(context);
        final available = media.size.height -
            media.padding.top -
            math.max(media.padding.bottom, media.viewInsets.bottom);
        final pageSize = ((available * .6) ~/ 56).clamp(1, 4).toInt();
        final pageCount = math.max(1, (items.length / pageSize).ceil());
        if (_page >= pageCount) _page = pageCount - 1;
        if (_page < 0) _page = 0;
        final start = _page * pageSize;
        final end = math.min(items.length, start + pageSize);
        final pageItems = items.sublist(start, end);
        final panelHeight = math.min(
            available, pageItems.length * 56.0 + (pageCount > 1 ? 70.0 : 0.0));
        return Positioned(
          right: media.padding.right,
          top: media.padding.top + (available - panelHeight) / 2,
          width: 48,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final challenge in pageItems)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Tooltip(
                    message: 'Cloudflare 验证 · ${challenge.key}',
                    child: Material(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      elevation: 3,
                      borderRadius: const BorderRadius.horizontal(
                          left: Radius.circular(16)),
                      child: InkWell(
                        key: ValueKey('cloudflare-edge-${challenge.key}'),
                        onTap: () => unawaited(center.open(challenge.key)),
                        borderRadius: const BorderRadius.horizontal(
                            left: Radius.circular(16)),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: CloudflareSiteIcon(
                              sourceKey: challenge.sourceKey,
                              origin: challenge.key,
                              size: 24,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (pageCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 4),
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.68),
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 40,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 32,
                            height: 22,
                            child: IconButton(
                              key: const Key('cloudflare-edge-prev'),
                              padding: EdgeInsets.zero,
                              tooltip: '上一页'.tl,
                              onPressed: _page > 0
                                  ? () => setState(() => _page--)
                                  : null,
                              icon: const Icon(Icons.keyboard_arrow_up,
                                  size: 18, color: Colors.white),
                            ),
                          ),
                          Text('${_page + 1}/$pageCount',
                              key: const Key('cloudflare-edge-page-indicator'),
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  height: 1.1)),
                          SizedBox(
                            width: 32,
                            height: 22,
                            child: IconButton(
                              key: const Key('cloudflare-edge-next'),
                              padding: EdgeInsets.zero,
                              tooltip: '下一页'.tl,
                              onPressed: _page < pageCount - 1
                                  ? () => setState(() => _page++)
                                  : null,
                              icon: const Icon(Icons.keyboard_arrow_down,
                                  size: 18, color: Colors.white),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

void showDialogMessage(BuildContext context, String title, String message) {
  showDialog(
      context: context,
      builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                  onPressed: () => App.back(context), child: Text("了解".tl))
            ],
          ));
}

void showConfirmDialog(BuildContext context, String title, String content,
    FutureOr<void> Function() onConfirm) {
  showDialog(
      context: context,
      builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(content),
            actions: [
              TextButton(
                  onPressed: () => App.back(context), child: Text("取消".tl)),
              TextButton(
                  onPressed: () {
                    App.back(context);
                    unawaited(
                        Future<void>.sync(onConfirm).catchError((error, stack) {
                      LogManager.addLog(
                        LogLevel.error,
                        "UI",
                        "Confirmation action failed: ${safeNetworkError(error)}\n$stack",
                      );
                      showToast(message: "操作失败".tl);
                    }));
                  },
                  child: Text("确认".tl)),
            ],
          ));
}

class LoadingDialogController {
  void Function()? closeDialog;

  bool closed = false;

  void close() {
    if (closed) {
      return;
    }
    closed = true;
    if (closeDialog == null) {
      // The navigator callback is assigned just after push(). If a caller
      // closes during that handoff, retry after the callback has a chance to
      // be installed instead of force-unwrapping null.
      Future.microtask(() => closeDialog?.call());
    } else {
      closeDialog!();
    }
  }
}

LoadingDialogController showLoadingDialog(BuildContext context,
    {void Function()? onCancel,
    bool barrierDismissible = true,
    bool allowCancel = true,
    String? message,
    String cancelButtonText = "Cancel"}) {
  var controller = LoadingDialogController();

  var loadingDialogRoute = DialogRoute(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (BuildContext context) {
        return Dialog(
          child: Container(
            width: 100,
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                const SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(),
                ),
                const SizedBox(
                  width: 16,
                ),
                Text(
                  message ?? 'Loading',
                  style: const TextStyle(fontSize: 16),
                ),
                const Spacer(),
                if (allowCancel)
                  TextButton(
                      onPressed: () {
                        controller.close();
                        onCancel?.call();
                      },
                      child: Text(cancelButtonText.tl))
              ],
            ),
          ),
        );
      });

  var navigator = Navigator.of(context);

  navigator.push(loadingDialogRoute).then((value) => controller.closed = true);

  controller.closeDialog = () {
    navigator.removeRoute(loadingDialogRoute);
  };

  return controller;
}

class ContentDialog extends StatelessWidget {
  const ContentDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
  });

  final String title;

  final Widget content;

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    var content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Appbar(
          title: Text(title),
          backgroundColor: Colors.transparent,
        ),
        this.content,
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: actions,
        ).paddingRight(12),
        const SizedBox(height: 16),
      ],
    );
    return Dialog(
      insetPadding: context.width < 400
          ? const EdgeInsets.symmetric(horizontal: 4)
          : const EdgeInsets.symmetric(horizontal: 16),
      child: IntrinsicWidth(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 600,
            minWidth: math.min(400, context.width - 16),
          ),
          child: MediaQuery.removePadding(
            removeTop: true,
            removeBottom: true,
            context: context,
            child: content,
          ),
        ),
      ),
    );
  }
}
