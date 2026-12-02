part of pica_reader;

class ComicImage extends StatefulWidget {
  /// Modified from flutter Image
  ComicImage({
    required ImageProvider image,
    super.key,
    double scale = 1.0,
    this.semanticLabel,
    this.excludeFromSemantics = false,
    this.width,
    this.height,
    this.onImageSize,
    this.color,
    this.opacity,
    this.colorBlendMode,
    this.fit,
    this.alignment = Alignment.center,
    this.repeat = ImageRepeat.noRepeat,
    this.centerSlice,
    this.matchTextDirection = false,
    this.gaplessPlayback = false,
    this.filterQuality = FilterQuality.medium,
    this.isAntiAlias = false,
    this.darkBackground,
    Map<String, String>? headers,
    int? cacheWidth,
    int? cacheHeight,
  })  : image = ResizeImage.resizeIfNeeded(cacheWidth, cacheHeight, image),
        assert(cacheWidth == null || cacheWidth > 0),
        assert(cacheHeight == null || cacheHeight > 0);

  final ImageProvider image;

  final String? semanticLabel;

  final bool excludeFromSemantics;

  final double? width;

  final double? height;

  final ValueChanged<Size>? onImageSize;

  final bool gaplessPlayback;

  final bool matchTextDirection;

  final Rect? centerSlice;

  final ImageRepeat repeat;

  final AlignmentGeometry alignment;

  final BoxFit? fit;

  final BlendMode? colorBlendMode;

  final FilterQuality filterQuality;

  final Animation<double>? opacity;

  final Color? color;

  final bool isAntiAlias;
  final bool? darkBackground;

  static void clear() => _ComicImageState.clear();

  @override
  State<ComicImage> createState() => _ComicImageState();
}

class _ComicImageState extends State<ComicImage> with WidgetsBindingObserver {
  static const _stalledLoadTimeout = Duration(seconds: 15);

  ImageStream? _imageStream;
  ImageInfo? _imageInfo;
  ImageChunkEvent? _loadingProgress;
  bool _isListeningToStream = false;
  late bool _invertColors;
  int? _frameNumber;
  bool _wasSynchronouslyLoaded = false;
  late DisposableBuildContext<State<ComicImage>> _scrollAwareContext;
  Object? _lastException;
  ImageStreamCompleterHandle? _completerHandle;
  ScrollPosition? _scrollPosition;
  Timer? _retryTimer;
  Timer? _stalledLoadTimer;
  int _automaticRetries = 0;
  int _stalledLoadRestarts = 0;
  bool _stalledLoadRecoveryInFlight = false;

  static final Map<int, Size> _cache = {};

  static clear() => _cache.clear();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollAwareContext = DisposableBuildContext<State<ComicImage>>(this);
  }

  @override
  void dispose() {
    assert(_imageStream != null);
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.isScrollingNotifier.removeListener(_handleScrollActivity);
    _stalledLoadTimer?.cancel();
    _stopListeningToStream();
    _completerHandle?.dispose();
    _scrollAwareContext.dispose();
    _replaceImage(info: null);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    _updateInvertColors();
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.isScrollingNotifier
          .removeListener(_handleScrollActivity);
      _scrollPosition = position;
      position?.isScrollingNotifier.addListener(_handleScrollActivity);
    }
    _resolveImage();

    if (TickerMode.valuesOf(context).enabled) {
      _listenToStream();
    } else {
      _stopListeningToStream(keepStreamAlive: true);
    }

    super.didChangeDependencies();
  }

  @override
  void didUpdateWidget(ComicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A fresh reader scope can replace cancelled work with the same cache key.
    if (!identical(widget.image, oldWidget.image)) {
      _automaticRetries = 0;
      _stalledLoadRestarts = 0;
      _resolveImage();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    setState(() {
      _updateInvertColors();
    });
  }

  @override
  void reassemble() {
    _resolveImage(); // in case the image cache was flushed
    super.reassemble();
  }

  void _updateInvertColors() {
    _invertColors = MediaQuery.maybeInvertColorsOf(context) ??
        SemanticsBinding.instance.accessibilityFeatures.invertColors;
  }

  void _resolveImage() {
    _retryTimer?.cancel();
    _retryTimer = null;
    // Stop deferred callbacks from resolving a superseded reader scope.
    _scrollAwareContext.dispose();
    _scrollAwareContext = DisposableBuildContext<State<ComicImage>>(this);
    final ScrollAwareImageProvider provider = ScrollAwareImageProvider<Object>(
      context: _scrollAwareContext,
      imageProvider: widget.image,
    );
    final ImageStream newStream =
        provider.resolve(createLocalImageConfiguration(
      context,
      size: widget.width != null && widget.height != null
          ? Size(widget.width!, widget.height!)
          : null,
    ));
    _updateSourceStream(newStream);
  }

  void _handleScrollActivity() {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_scrollPosition?.isScrollingNotifier.value ?? false) {
      _automaticRetries = 0;
      _stalledLoadRestarts = 0;
      _stalledLoadTimer?.cancel();
      _stalledLoadTimer = null;
    } else {
      _scheduleRetry();
      _scheduleStalledLoadRecovery();
    }
  }

  bool get _canRecoverStalledLoad {
    if (!mounted ||
        !_isListeningToStream ||
        _imageInfo != null ||
        _lastException != null ||
        _stalledLoadRestarts >= 1 ||
        _stalledLoadRecoveryInFlight ||
        (_scrollPosition?.isScrollingNotifier.value ?? false)) {
      return false;
    }
    ImageProvider provider = widget.image;
    if (provider is ResizeImage) provider = provider.imageProvider;
    return provider is BaseImageProvider &&
        !(provider is StreamImageProvider &&
            provider.taskScope?.isCancelled == true);
  }

  void _scheduleStalledLoadRecovery() {
    _stalledLoadTimer?.cancel();
    _stalledLoadTimer = null;
    if (!_canRecoverStalledLoad) return;
    _stalledLoadTimer = Timer(_stalledLoadTimeout, () {
      _stalledLoadTimer = null;
      if (!_canRecoverStalledLoad) return;
      _stalledLoadRestarts++;
      unawaited(_recoverStalledLoad());
    });
  }

  Future<void> _recoverStalledLoad() async {
    if (!mounted ||
        !_isListeningToStream ||
        _imageInfo != null ||
        _lastException != null ||
        (_scrollPosition?.isScrollingNotifier.value ?? false)) {
      return;
    }
    _stalledLoadRecoveryInFlight = true;
    final provider = widget.image;
    final oldStream = _imageStream;
    _stopListeningToStream();
    try {
      final key = await provider.obtainKey(createLocalImageConfiguration(
        context,
        size: widget.width != null && widget.height != null
            ? Size(widget.width!, widget.height!)
            : null,
      ));
      PaintingBinding.instance.imageCache.evict(key, includeLive: true);
    } catch (_) {
      // Resolving again is still useful if the cache entry was already gone.
    }
    if (!mounted) return;
    _stalledLoadRecoveryInFlight = false;
    if (identical(_imageStream, oldStream)) {
      _imageStream = null;
      _resolveImage();
    }
    if (!_isListeningToStream) _listenToStream();
    if (!TickerMode.valuesOf(context).enabled) {
      _stopListeningToStream(keepStreamAlive: true);
    }
  }

  bool get _canRetry {
    if (!mounted ||
        !_isListeningToStream ||
        _lastException == null ||
        _lastException is BadRequestException ||
        _automaticRetries >= 1 ||
        (_scrollPosition?.isScrollingNotifier.value ?? false)) {
      return false;
    }
    ImageProvider provider = widget.image;
    if (provider is ResizeImage) provider = provider.imageProvider;
    return provider is! FileImageProvider &&
        !(provider is StreamImageProvider &&
            provider.taskScope?.isCancelled == true);
  }

  void _scheduleRetry() {
    if (_retryTimer != null || !_canRetry) return;
    // Visible images are not covered by the controller's preload retry queue.
    _retryTimer = Timer(const Duration(milliseconds: 250), () {
      _retryTimer = null;
      if (!_canRetry) return;
      _automaticRetries++;
      _resolveImage();
    });
  }

  ImageStreamListener? _imageStreamListener;
  ImageStreamListener _getListener({bool recreateListener = false}) {
    if (_imageStreamListener == null || recreateListener) {
      _lastException = null;
      _imageStreamListener = ImageStreamListener(
        _handleImageFrame,
        onChunk: _handleImageChunk,
        onError: (Object error, StackTrace? stackTrace) {
          if (!mounted) return;
          _stalledLoadTimer?.cancel();
          _stalledLoadTimer = null;
          setState(() {
            _lastException = error;
          });
          _scheduleRetry();
        },
      );
    }
    return _imageStreamListener!;
  }

  void _handleImageFrame(ImageInfo imageInfo, bool synchronousCall) {
    if (!mounted) {
      imageInfo.dispose();
      return;
    }
    final size = Size(
        imageInfo.image.width.toDouble(), imageInfo.image.height.toDouble());
    _retryTimer?.cancel();
    _retryTimer = null;
    _stalledLoadTimer?.cancel();
    _stalledLoadTimer = null;
    _cache[widget.image.hashCode] = size;
    widget.onImageSize?.call(size);
    setState(() {
      _replaceImage(info: imageInfo);
      _loadingProgress = null;
      _lastException = null;
      _frameNumber = _frameNumber == null ? 0 : _frameNumber! + 1;
      _wasSynchronouslyLoaded = _wasSynchronouslyLoaded | synchronousCall;
    });
  }

  void _handleImageChunk(ImageChunkEvent event) {
    if (!mounted) return;
    setState(() {
      _loadingProgress = event;
      _lastException = null;
    });
    _scheduleStalledLoadRecovery();
  }

  void _replaceImage({required ImageInfo? info}) {
    final ImageInfo? oldImageInfo = _imageInfo;
    SchedulerBinding.instance
        .addPostFrameCallback((_) => oldImageInfo?.dispose());
    _imageInfo = info;
  }

  // Updates _imageStream to newStream, and moves the stream listener
  // registration from the old stream to the new stream (if a listener was
  // registered).
  void _updateSourceStream(ImageStream newStream) {
    if (_imageStream?.key == newStream.key) {
      return;
    }

    _stalledLoadTimer?.cancel();
    _stalledLoadTimer = null;

    if (_isListeningToStream) {
      _imageStream!.removeListener(_getListener());
    }

    if (!widget.gaplessPlayback) {
      setState(() {
        _replaceImage(info: null);
      });
    }

    setState(() {
      _loadingProgress = null;
      _lastException = null;
      _frameNumber = null;
      _wasSynchronouslyLoaded = false;
    });

    _imageStream = newStream;
    if (_isListeningToStream) {
      _imageStream!.addListener(_getListener());
      _scheduleStalledLoadRecovery();
    }
  }

  void _listenToStream() {
    if (_isListeningToStream) {
      return;
    }

    _imageStream!.addListener(_getListener());
    _completerHandle?.dispose();
    _completerHandle = null;

    _isListeningToStream = true;
    _scheduleRetry();
    _scheduleStalledLoadRecovery();
  }

  /// Stops listening to the image stream, if this state object has attached a
  /// listener.
  ///
  /// If the listener from this state is the last listener on the stream, the
  /// stream will be disposed. To keep the stream alive, set `keepStreamAlive`
  /// to true, which create [ImageStreamCompleterHandle] to keep the completer
  /// alive and is compatible with the [TickerMode] being off.
  void _stopListeningToStream({bool keepStreamAlive = false}) {
    _retryTimer?.cancel();
    _retryTimer = null;
    _stalledLoadTimer?.cancel();
    _stalledLoadTimer = null;
    if (!_isListeningToStream) {
      return;
    }

    if (keepStreamAlive &&
        _completerHandle == null &&
        _imageStream?.completer != null) {
      _completerHandle = _imageStream!.completer!.keepAlive();
    }

    _imageStream!.removeListener(_getListener());
    _isListeningToStream = false;
  }

  @override
  Widget build(BuildContext context) {
    final width = widget.width ?? MediaQuery.of(context).size.width;
    final size = _cache[widget.image.hashCode];
    final height =
        size == null ? widget.height : width * size.height / size.width;

    if (_lastException != null) {
      // display error and retry button on screen
      return SizedBox(
        width: width,
        height: height ?? 300,
        child: Center(
          child: SizedBox(
            height: 300,
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: Text(
                      _lastException.toString(),
                      maxLines: 3,
                    ),
                  ),
                ),
                const SizedBox(
                  height: 4,
                ),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Listener(
                    onPointerDown: (details) {
                      TapController.ignoreNextTap = true;
                      _resolveImage();
                    },
                    child: const SizedBox(
                      width: 84,
                      height: 36,
                      child: Center(
                        child: Text(
                          "Retry",
                          style: TextStyle(color: Colors.blue),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(
                  height: 16,
                ),
              ],
            ),
          ),
        ),
      );
    }

    var brightness = Theme.of(context).brightness;
    if (widget.darkBackground ?? appdata.appSettings.useDarkBackground) {
      brightness = Brightness.dark;
    }

    if (_imageInfo != null) {
      // build image
      Widget result = RawImage(
        // Do not clone the image, because RawImage is a stateless wrapper.
        // The image will be disposed by this state object when it is not needed
        // anymore, such as when it is unmounted or when the image stream pushes
        // a new image.
        image: _imageInfo?.image,
        debugImageLabel: _imageInfo?.debugLabel,
        width: width,
        height: height,
        scale: _imageInfo?.scale ?? 1.0,
        color: widget.color,
        opacity: widget.opacity,
        colorBlendMode: widget.colorBlendMode,
        fit: widget.fit,
        alignment: widget.alignment,
        repeat: widget.repeat,
        centerSlice: widget.centerSlice,
        matchTextDirection: widget.matchTextDirection,
        invertColors: _invertColors,
        isAntiAlias: widget.isAntiAlias,
        filterQuality: widget.filterQuality,
      );

      if (!widget.excludeFromSemantics) {
        result = Semantics(
          container: widget.semanticLabel != null,
          image: true,
          label: widget.semanticLabel ?? '',
          child: result,
        );
      }
      result = SizedBox(
        width: width,
        height: height,
        child: Center(
          child: result,
        ),
      );
      return result;
    } else {
      // build progress
      return SizedBox(
        width: width,
        height: height ?? 300,
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              backgroundColor: brightness == Brightness.dark
                  ? Colors.white24
                  : Colors.black12,
              strokeWidth: 3,
              value: (_loadingProgress != null &&
                      _loadingProgress!.expectedTotalBytes != null &&
                      _loadingProgress!.expectedTotalBytes! != 0)
                  ? _loadingProgress!.cumulativeBytesLoaded /
                      _loadingProgress!.expectedTotalBytes!
                  : 0,
            ),
          ),
        ),
      );
    }
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder description) {
    super.debugFillProperties(description);
    description.add(DiagnosticsProperty<ImageStream>('stream', _imageStream));
    description.add(DiagnosticsProperty<ImageInfo>('pixels', _imageInfo));
    description.add(DiagnosticsProperty<ImageChunkEvent>(
        'loadingProgress', _loadingProgress));
    description.add(DiagnosticsProperty<int>('frameNumber', _frameNumber));
    description.add(DiagnosticsProperty<bool>(
        'wasSynchronouslyLoaded', _wasSynchronouslyLoaded));
  }
}
