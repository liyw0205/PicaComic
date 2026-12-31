part of 'components.dart';

/// Actionable presentation of a source failure, falling back to [raw] when no
/// classified failure is available. Source-specific hints are preserved as
/// detail text and Cloudflare challenge markers stay intact for [NetworkError].
String sourceFailureMessage(Object? cause, String? raw,
    {bool fallbackExhausted = false}) {
  final cf = CloudflareException.fromString(raw ?? '');
  if (cf != null) {
    return raw!;
  }
  return describeSourceFailure(cause ?? raw,
          detail: raw,
          fallbackExhausted: fallbackExhausted)
      .message;
}

// Keep the source protocol intact: retries and session invalidation use the raw errors.
String? loginErrorHint(String raw) {
  final message = raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^(?:(?:exception|error|jsexception):\s*)+'), '');
  return switch (message) {
    'not login' || 'login required' => '未登录，请先在「账号管理」登录该来源'.tl,
    'login expired' => '登录状态已失效，请前往「账号管理」重新登录'.tl,
    'login expired and re-login failed' ||
    '登录失效且重新登录失败' =>
      '登录已过期且自动重新登录失败，请前往「账号管理」重新登录'.tl,
    _ => null,
  };
}

class _AccountsButton extends StatelessWidget {
  const _AccountsButton();

  @override
  Widget build(BuildContext context) => TextButton(
      onPressed: () {
        hideAllMessages();
        final target = Navigator.maybeOf(context) == null
            ? App.navigatorKey.currentState?.overlay?.context
            : context;
        if (target != null) showPopUpWidget(target, const AccountsPage());
      },
      child: Text('去账号管理登录'.tl));
}

class InlineError extends StatelessWidget {
  const InlineError(this.message, {super.key, this.style, this.textAlign});
  final String message;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final hint = loginErrorHint(message);
    final text = Text(hint ?? message, style: style, textAlign: textAlign);
    return hint == null
        ? text
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [text, const _AccountsButton()]);
  }
}

class NetworkError extends StatefulWidget {
  const NetworkError({
    super.key,
    required this.message,
    this.retry,
    this.withAppbar = true,
  });

  final String message;

  final void Function()? retry;

  final bool withAppbar;

  @override
  State<NetworkError> createState() => _NetworkErrorState();
}

class _NetworkErrorState extends State<NetworkError> {
  final _retryOwner = Object();
  Uri? _challengeUri;
  late final DateTime _mountedAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _registerChallenge();
  }

  @override
  void didUpdateWidget(covariant NetworkError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message ||
        oldWidget.retry != widget.retry) {
      _releaseChallenge();
      _registerChallenge();
    }
  }

  void _registerChallenge() {
    final message = widget.message;
    final exception = CloudflareException.fromString(message);
    if (exception == null) return;
    if (describeSourceFailure(CloudflareException(exception.url),
                detail: message)
            .action !=
        SourceFailureAction.verify) {
      return;
    }
    // Error widgets often mount while the root overlay is already building.
    // Register after that frame rather than notifying its ancestor mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.message != message) return;
      final center = CloudflareChallengeCenter.instance;
      center.enqueue(exception, pageErrorSince: _mountedAt);
      final uri = Uri.parse(exception.url);
      _challengeUri = uri;
      center.bindRetry(uri, _retryOwner, () {
        if (mounted && widget.message == message) widget.retry?.call();
      });
    });
  }

  void _releaseChallenge() {
    final uri = _challengeUri;
    if (uri != null) {
      CloudflareChallengeCenter.instance.releaseRetry(uri, _retryOwner);
      _challengeUri = null;
    }
  }

  @override
  void dispose() {
    _releaseChallenge();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfe = CloudflareException.fromString(widget.message);
    final presentation = describeSourceFailure(cfe, detail: widget.message);
    // Keep source-specific text verbatim (including loginErrorHint and CF
    // challenge markers); translate only actionable wait/verify states.
    final visibleMessage = cfe != null
        ? '需要进行Cloudflare验证'.tl
        : presentation.action == SourceFailureAction.wait ||
                presentation.action == SourceFailureAction.verify ||
                presentation.overrideDetail ||
                (presentation.fallbackExhausted &&
                    widget.message.contains('fallbackExhausted'))
            ? presentation.message
            : widget.message;
    Widget body = Center(
      child: SingleChildScrollView(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.error_outline,
            size: 60,
          ),
          const SizedBox(
            height: 4,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: InlineError(
              visibleMessage,
              textAlign: TextAlign.center,
            ),
          ),
          if (presentation.fallbackExhausted && cfe == null)
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('回退已耗尽'.tl)),
          if (widget.retry != null && cfe == null)
            const SizedBox(
              height: 4,
            ),
          // Explicit manual retry must not be silently swallowed by a stale
          // circuit cooldown (for example right after switching proxy).
          if (widget.retry != null && cfe == null)
            FilledButton(
              onPressed: () {
                SourceNetworkPolicy.instance.resetCircuits();
                widget.retry!.call();
              },
              child: Text('重试'.tl),
            ),
          if (cfe != null)
            FilledButton(
              key: const Key('cloudflare-inline-verify'),
              onPressed: () =>
                  unawaited(passCloudflare(cfe, widget.retry ?? () {})),
              child: Text("验证并重试".tl),
            ),
        ],
      )),
    );
    if (widget.withAppbar) {
      body = Column(
        children: [
          const Appbar(title: Text("")),
          Expanded(
            child: body,
          )
        ],
      );
    }
    return Material(
      child: body,
    );
  }
}

class ListLoadingIndicator extends StatelessWidget {
  const ListLoadingIndicator({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: double.infinity,
      height: 80,
      child: Center(
        child: FiveDotLoadingAnimation(),
      ),
    );
  }
}

abstract class LoadingState<T extends StatefulWidget, S extends Object>
    extends State<T> {
  bool isLoading = false;

  int _requestGeneration = 0;

  S? data;

  String? error;

  Future<Res<S>> loadData();

  Widget buildContent(BuildContext context, S data);

  Widget? buildFrame(BuildContext context, Widget child) => null;

  Widget buildLoading() {
    return Center(
      child: const CircularProgressIndicator(
        strokeWidth: 2,
      ).fixWidth(32).fixHeight(32),
    );
  }

  void retry() {
    if (!mounted) return;
    SourceNetworkPolicy.instance.resetCircuits();
    setState(() {
      isLoading = true;
      error = null;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_requestGeneration;
    try {
      final value = await loadData();
      if (!mounted || generation != _requestGeneration) return;
      if (value.success) {
        setState(() {
          isLoading = false;
          data = value.data;
        });
      } else {
        setState(() {
          isLoading = false;
          error = value.errorMessage ?? "Network Error";
        });
      }
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        isLoading = false;
        error = safeNetworkError(e);
      });
    }
  }

  Widget buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            error!,
            maxLines: 3,
          ),
          const SizedBox(height: 12),
          Button.text(
            onPressed: retry,
            child: const Text("Retry"),
          )
        ],
      ),
    ).paddingHorizontal(16);
  }

  @override
  @mustCallSuper
  void initState() {
    super.initState();
    isLoading = true;
    Future.microtask(() => unawaited(_load()));
  }

  @override
  void dispose() {
    _requestGeneration++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget child;

    if (isLoading) {
      child = buildLoading();
    } else if (error != null) {
      child = buildError();
    } else {
      child = buildContent(context, data!);
    }

    return buildFrame(context, child) ?? child;
  }
}

abstract class MultiPageLoadingState<T extends StatefulWidget, S extends Object>
    extends State<T> {
  bool _isFirstLoading = true;

  bool _isLoading = false;

  List<S>? data;

  String? _error;

  int _page = 1;

  int? _maxPage;

  int _requestGeneration = 0;

  Future<Res<List<S>>> loadData(int page);

  Widget? buildFrame(BuildContext context, Widget child) => null;

  Widget buildContent(BuildContext context, List<S> data);

  bool get isLoading => _isLoading || _isFirstLoading;

  bool get isFirstLoading => _isFirstLoading;

  // Unknown totals remain pageable until a response provides a final page.
  bool get haveNextPage => _maxPage == null || _page <= _maxPage!;

  void nextPage() {
    if (_maxPage != null && _page > _maxPage!) return;
    if (_isLoading) return;
    final requestedPage = _page;
    final generation = _requestGeneration;
    _isLoading = true;
    unawaited(() async {
      try {
        final value = await loadData(requestedPage);
        if (!mounted || generation != _requestGeneration) return;
        if (value.success) {
          _page = requestedPage + 1;
          if (value.subData is int) {
            _maxPage = value.subData as int;
          }
          if (value.data.isEmpty) {
            _maxPage =
                value.subData is int ? value.subData as int : requestedPage;
          }
          setState(() {
            _isLoading = false;
            data!.addAll(value.data);
          });
        } else {
          var message = value.errorMessage ?? "Network Error";
          if (message.length > 20) {
            message = "${message.substring(0, 20)}...";
          }
          setState(() => _isLoading = false);
          context.showMessage(message: message);
        }
      } catch (_) {
        if (!mounted || generation != _requestGeneration) return;
        setState(() => _isLoading = false);
        context.showMessage(message: "Network Error");
      }
    }());
  }

  void reset() {
    setState(() {
      _isFirstLoading = true;
      _isLoading = false;
      data = null;
      _error = null;
      _page = 1;
      _maxPage = null;
    });
    firstLoad();
  }

  void firstLoad() {
    final generation = ++_requestGeneration;
    Future.microtask(() {
      final requestedPage = _page;
      () async {
        try {
          final value = await loadData(requestedPage);
          if (!mounted || generation != _requestGeneration) return;
          if (value.success) {
            _page = requestedPage + 1;
            if (value.subData is int) {
              _maxPage = value.subData as int;
            }
            if (value.data.isEmpty) {
              _maxPage = requestedPage;
            }
            setState(() {
              _isFirstLoading = false;
              data = value.data;
            });
          } else {
            setState(() {
              _isFirstLoading = false;
              _error = value.errorMessage ?? "Network Error";
            });
          }
        } catch (_) {
          if (!mounted || generation != _requestGeneration) return;
          setState(() {
            _isFirstLoading = false;
            _error = "Network Error";
          });
        }
      }();
    });
  }

  @override
  void initState() {
    firstLoad();
    super.initState();
  }

  Widget buildLoading(BuildContext context) {
    return Center(
      child: const CircularProgressIndicator(
        strokeWidth: 2,
      ).fixWidth(32).fixHeight(32),
    );
  }

  Widget buildError(BuildContext context, String error) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(error, maxLines: 3),
          const SizedBox(height: 12),
          Button.outlined(
            onPressed: () {
              reset();
            },
            child: const Text("Retry"),
          )
        ],
      ),
    ).paddingHorizontal(16);
  }

  @override
  Widget build(BuildContext context) {
    Widget child;

    if (_isFirstLoading) {
      child = buildLoading(context);
    } else if (_error != null) {
      child = buildError(context, _error!);
    } else {
      child = NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.pixels ==
              notification.metrics.maxScrollExtent) {
            nextPage();
          }
          return false;
        },
        child: buildContent(context, data!),
      );
    }

    return buildFrame(context, child) ?? child;
  }
}

class FiveDotLoadingAnimation extends StatefulWidget {
  const FiveDotLoadingAnimation({super.key});

  @override
  State<FiveDotLoadingAnimation> createState() =>
      _FiveDotLoadingAnimationState();
}

class _FiveDotLoadingAnimationState extends State<FiveDotLoadingAnimation>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
      upperBound: 6,
    )..repeat(min: 0, max: 5.2, period: const Duration(milliseconds: 1200));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static const _colors = [
    Colors.red,
    Colors.green,
    Colors.blue,
    Colors.yellow,
    Colors.purple
  ];

  static const _padding = 12.0;

  static const _dotSize = 12.0;

  static const _height = 24.0;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return SizedBox(
            width: _dotSize * 5 + _padding * 6,
            height: _height,
            child: Stack(
              children: List.generate(5, (index) => buildDot(index)),
            ),
          );
        });
  }

  Widget buildDot(int index) {
    var value = _controller.value;
    var startValue = index * 0.8;
    return Positioned(
      left: index * _dotSize + (index + 1) * _padding,
      bottom: (math.sin(math.pi / 2 * (value - startValue).clamp(0, 2))) *
          (_height - _dotSize),
      child: Container(
        width: _dotSize,
        height: _dotSize,
        decoration: BoxDecoration(
          color: _colors[index],
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
