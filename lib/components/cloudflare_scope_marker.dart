part of components;

/// Publishes which Cloudflare edge verification buttons belong on screen.
///
/// The marker claims the global scope only while [active] is true, its route is
/// the current route (pushed pages hide background scopes) and TickerMode is
/// enabled (inactive tabs never overwrite the active tab's scope). Inside a
/// keep-alive PageView the switcher passes an explicit [active] flag so
/// off-screen pages cannot leave a stale scope behind. Registration happens in
/// a post-frame callback because notifying during build would mark the root
/// overlay dirty mid-build.
class CloudflareScopeMarker extends StatefulWidget {
  const CloudflareScopeMarker({
    required this.scope,
    required this.child,
    this.active = true,
    super.key,
  });

  CloudflareScopeMarker.sources(
    Set<String> sourceKeys, {
    required this.child,
    this.active = true,
    super.key,
  }) : scope = CloudflareScope.sources(sourceKeys);

  const CloudflareScopeMarker.all({
    required this.child,
    this.active = true,
    super.key,
  }) : scope = const CloudflareScope.all();

  final CloudflareScope scope;
  final Widget child;
  final bool active;

  @override
  State<CloudflareScopeMarker> createState() => _CloudflareScopeMarkerState();
}

class _CloudflareScopeMarkerState extends State<CloudflareScopeMarker> {
  bool _registered = false;
  bool _syncScheduled = false;

  void _sync() {
    _syncScheduled = false;
    if (!mounted) return;
    final center = CloudflareChallengeCenter.instance;
    final routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    final claim = widget.active && routeCurrent && TickerMode.of(context);
    if (claim) {
      _registered = true;
      center.activateScope(this, widget.scope);
    } else if (_registered) {
      _registered = false;
      center.deactivateScope(this);
    }
  }

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant CloudflareScopeMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.scope != widget.scope ||
        oldWidget.child != widget.child) {
      _scheduleSync();
    }
  }

  @override
  void dispose() {
    if (_registered) {
      _registered = false;
      final owner = this;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        CloudflareChallengeCenter.instance.deactivateScope(owner);
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
