import 'dart:async';
import 'package:pica_comic/network/iwara/iwara_web_bridge.dart';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/app_shortcuts.dart';
import 'package:pica_comic/components/window_frame.dart';
import 'package:pica_comic/debug/mcp_route_observer.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/follow_updates/checker.dart';
import 'package:pica_comic/foundation/interface_font_manager.dart';
import 'package:pica_comic/foundation/history_widget_updater.dart';
import 'package:pica_comic/foundation/history_widget_launch_controller.dart';
import 'package:pica_comic/foundation/download_foreground_launch_controller.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';
import 'package:pica_comic/init.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/pages/auth_page.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/pages/download_foreground_navigation.dart';
import 'package:pica_comic/pages/startup_recovery.dart';
import 'package:pica_comic/pages/welcome_page.dart';
import 'package:pica_comic/pages/reader/history_widget_navigation.dart';
import 'package:pica_comic/tools/block_screenshot.dart';
import 'package:pica_comic/tools/mouse_listener.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:window_manager/window_manager.dart';

import 'components/components.dart';
import 'network/webdav.dart';
import 'package:pica_comic/debug/frame_timing_probe.dart';

bool notFirstUse = false;

void main(List<String> args) {
  if (runWebViewTitleBarWidget(args)) {
    return;
  }
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      final startup = await init(waitForOptional: false);
      FlutterError.onError = (details) {
        LogManager.addLog(
          LogLevel.error,
          "Unhandled Exception",
          "${safeNetworkError(details.exception)}\n${details.stack}",
        );
        unawaited(LogManager.flush());
      };
      if (startup.ready) notFirstUse = appdata.firstUse[3] == '1';
      runApp(
        StartupGate(
          initialResult: startup,
          retry: () async {
            final result = await init(waitForOptional: false);
            if (result.ready) {
              notFirstUse = appdata.firstUse[3] == '1';
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(runDeferredStartup());
              });
            }
            return result;
          },
          applicationBuilder: () => const MyApp(),
        ),
      );
      if (startup.ready) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(runDeferredStartup());
        });
      }
      if (App.isDesktop) {
        await windowManager.ensureInitialized();
        windowManager.waitUntilReadyToShow().then((_) async {
          await windowManager.setTitleBarStyle(
            TitleBarStyle.hidden,
            windowButtonVisibility: App.isMacOS,
          );
          if (App.isLinux) {
            await windowManager.setBackgroundColor(Colors.transparent);
          }
          await windowManager.setMinimumSize(const Size(500, 600));
          if (!App.isLinux && startup.ready) {
            // https://github.com/leanflutter/window_manager/issues/460
            var placement = await WindowPlacement.loadFromFile();
            await placement.applyToWindow();
            await windowManager.show();
            WindowPlacement.loop();
          } else if (!startup.ready) {
            await windowManager.show();
          }
        });
      }
    },
    (error, stack) {
      LogManager.addLog(
        LogLevel.error,
        "Unhandled Exception",
        "${safeNetworkError(error)}\n$stack",
      );
      unawaited(LogManager.flush());
    },
  );
}

class MyApp extends StatefulWidget {
  const MyApp(
      {super.key,
      this.historyWidgetUpdater,
      this.historyWidgetLaunchController,
      this.downloadForegroundLaunchController});

  final HistoryWidgetUpdater? historyWidgetUpdater;
  final HistoryWidgetLaunchController? historyWidgetLaunchController;
  final DownloadForegroundLaunchController? downloadForegroundLaunchController;

  static void Function()? updater;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  DateTime time = DateTime.fromMillisecondsSinceEpoch(0);

  bool forceRebuild = false;

  Timer? _proxyRefreshTimer;

  late final HistoryWidgetUpdater _historyWidgetUpdater;
  late final HistoryWidgetLaunchController _historyWidgetLaunchController;
  late final HistoryWidgetNavigation _historyWidgetNavigation;
  late final DownloadForegroundLaunchController _downloadLaunchController;
  late final int _downloadOwner;
  late final void Function() _downloadLaunchAvailable;
  late final Notifications _notifications;

  StreamSubscription<dynamic>? _mouseButtonSubscription;

  OverlayEntry? hideContentOverlay;

  void hideContent() {
    if (hideContentOverlay != null) return;
    hideContentOverlay = OverlayEntry(
      builder: (context) => Container(
        width: MediaQuery.of(context).size.width,
        height: MediaQuery.of(context).size.width,
        color: Theme.of(context).colorScheme.surface,
      ),
    );
    OverlayWidget.addOverlay(hideContentOverlay!);
  }

  void showContent() {
    hideContentOverlay = null;
    OverlayWidget.removeAll();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _historyWidgetNavigation.lifecycleChanged(state);
    // Give queued diagnostics a chance to reach disk before the process is
    // backgrounded or detached. The call is intentionally fire-and-forget so
    // lifecycle handling never blocks the UI thread.
    if (state != AppLifecycleState.resumed) {
      unawaited(LogManager.flush());
    } else {
      _historyWidgetUpdater.requestRefresh();
    }
    bool enableAuth = appdata.settings[13] == "1";
    if (App.isAndroid && appdata.settings[38] == "1") {
      try {
        FlutterDisplayMode.setHighRefreshRate();
      } catch (e) {
        // ignore
      }
    }
    unawaited(setNetworkProxy());
    if (state == AppLifecycleState.resumed) {
      // Returning to the app often follows toggling a system VPN/proxy; let
      // the next user-visible request retry immediately instead of waiting
      // out a circuit cooldown opened on the previous network path.
      SourceNetworkPolicy.instance.resetCircuits();
    }
    scheduleMicrotask(() {
      if (state == AppLifecycleState.hidden && enableAuth) {
        if (!AuthPage.lock && appdata.settings[13] == "1") {
          AuthPage.initial = false;
          AuthPage.lock = true;
          App.to(App.globalContext!, () => const AuthPage());
        }
      }

      if (state == AppLifecycleState.inactive && enableAuth) {
        hideContent();
      } else if (state == AppLifecycleState.resumed) {
        showContent();
        unawaited(FollowUpdateChecker.instance.checkAutomatically());
        unawaited(Future.delayed(
          const Duration(milliseconds: 200),
          checkClipboard,
        ));
      }

      if (DateTime.now().millisecondsSinceEpoch - time.millisecondsSinceEpoch >
          7200000) {
        Webdav.syncData();
        time = DateTime.now();
      }
    });
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(OcrWorker.instance.release());
    BaseImageProvider.clearCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    super.didHaveMemoryPressure();
  }

  @override
  void initState() {
    _historyWidgetUpdater =
        widget.historyWidgetUpdater ?? HistoryWidgetUpdater();
    _historyWidgetNavigation = HistoryWidgetNavigation();
    _historyWidgetLaunchController = widget.historyWidgetLaunchController ??
        HistoryWidgetLaunchController(
          isReady: () => _historyWidgetNavigation.isReady,
          isAllowed: () => _historyWidgetNavigation.isAllowed,
          open: _historyWidgetNavigation.open,
        );
    final downloadNavigation =
        DownloadForegroundNavigation(_historyWidgetNavigation);
    _notifications = notifications;
    _downloadLaunchController = widget.downloadForegroundLaunchController ??
        DownloadForegroundLaunchController(
          isReady: () => mounted && downloadNavigation.isReady,
          open: downloadNavigation.open,
          takeLocal: _notifications.takeDownloadLaunch,
        );
    _downloadOwner = _notifications.acquireDownloadProgress();
    _downloadLaunchAvailable = _downloadLaunchController.request;
    _notifications.listenForDownloadLaunches(_downloadLaunchAvailable);
    _historyWidgetNavigation.onReadinessChanged = () {
      _historyWidgetLaunchController.readinessChanged();
      _downloadLaunchController.readinessChanged();
    };
    _historyWidgetNavigation.start();
    MyApp.updater = () => setState(() => forceRebuild = true);
    InterfaceFontManager.instance.addListener(_refreshInterfaceFont);
    time = DateTime.now();
    TagsTranslation.readData();
    if (App.isAndroid && appdata.settings[38] == "1") {
      try {
        FlutterDisplayMode.setHighRefreshRate();
      } finally {}
    }
    _mouseButtonSubscription = listenMouseSideButtonToBack();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_historyWidgetUpdater.start());
      _historyWidgetLaunchController.start();
      _downloadLaunchController.start();
      unawaited(_notifications.captureDownloadLaunch());
      unawaited(_initializeDownloadProgress());
      unawaited(FollowUpdateChecker.instance.checkAutomatically());
    });
    _proxyRefreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (vpnAutoSwitchEnabled) {
        unawaited(setNetworkProxy());
      }
    });
    unawaited(_notifications.init());
    if (appdata.settings[12] == "1") {
      blockScreenshot();
    }
    final screenShortest = WidgetsBinding.instance.platformDispatcher.views
        .fold<double>(
            double.infinity,
            (min, v) => v.physicalSize.shortestSide / v.devicePixelRatio < min
                ? v.physicalSize.shortestSide / v.devicePixelRatio
                : min);
    // Adaptive memory budget: keep compact phones lighter while giving tablets
    // and desktops more headroom. Covers now decode at their slot width
    // (~0.1 MB each instead of ~2-4 MB), so a smaller budget still holds
    // several screens of covers and leaves room for comic pages.
    final budgetMb = !screenShortest.isFinite
        ? 120
        : screenShortest >= 720
            ? 180
            : 100;
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        budgetMb * 1024 * 1024;
    FrameTimingProbe.instance.start();
    super.initState();
  }

  Future<void> _initializeDownloadProgress() async {
    await _notifications.initializeDownloadProgress(_downloadOwner);
    if (mounted) await downloadManager.refreshDownloadNotification();
  }

  @override
  void dispose() {
    _historyWidgetNavigation.close();
    unawaited(_historyWidgetLaunchController.close());
    unawaited(_historyWidgetUpdater.close());
    _notifications.stopListeningForDownloadLaunches(_downloadLaunchAvailable);
    unawaited(_downloadLaunchController.close());
    unawaited(_notifications.closeDownloadProgress(owner: _downloadOwner));
    unawaited(_mouseButtonSubscription?.cancel().catchError(
      (Object error, StackTrace stack) {
        LogManager.addLog(LogLevel.warning, 'Mouse listener',
            'Cancel failed: ${safeNetworkError(error)}\n$stack');
      },
    ));
    _proxyRefreshTimer?.cancel();
    InterfaceFontManager.instance.removeListener(_refreshInterfaceFont);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    setState(() {});
  }

  void _refreshInterfaceFont() {
    if (mounted) setState(() {});
  }

  (ColorScheme, ColorScheme) _generateColorSchemes(
    ColorScheme? light,
    ColorScheme? dark,
  ) {
    Color? color;
    if (int.parse(appdata.settings[27]) != 0) {
      color = colors[int.parse(appdata.settings[27]) - 1];
    } else {
      color = light?.primary ?? Colors.blueAccent;
    }
    light = ColorScheme.fromSeed(seedColor: color);
    dark = ColorScheme.fromSeed(seedColor: color, brightness: Brightness.dark);
    if (appdata.settings[84] == "1") {
      dark = dark.copyWith(surface: Colors.black).harmonized();
    }
    return (light, dark);
  }

  @override
  Widget build(BuildContext context) {
    if (forceRebuild) {
      forceRebuild = false;
      void rebuild(Element el) {
        el.markNeedsBuild();
        el.visitChildren(rebuild);
      }

      (context as Element).visitChildren(rebuild);
    }
    return DynamicColorBuilder(
      builder: (light, dark) {
        var (lightColor, darkColor) = _generateColorSchemes(light, dark);
        return MaterialApp(
          title: 'Pica Comic',
          debugShowCheckedModeBanner: false,
          navigatorKey: App.navigatorKey,
          navigatorObservers: [
            _historyWidgetNavigation.observer,
            McpDebugRouteObserver.instance,
          ],
          theme: ThemeData(
            colorScheme: lightColor,
            useMaterial3: true,
            fontFamily: InterfaceFontManager.instance.activeFontFamily ??
                (App.isWindows ? "font" : ""),
          ),
          darkTheme: ThemeData(
            colorScheme: darkColor,
            useMaterial3: true,
            fontFamily: InterfaceFontManager.instance.activeFontFamily ??
                (App.isWindows ? "font" : ""),
            brightness: Brightness.dark,
          ),
          themeMode: appdata.appSettings.darkMode == 2
              ? ThemeMode.dark
              : appdata.appSettings.darkMode == 1
                  ? ThemeMode.light
                  : ThemeMode.system,
          onGenerateRoute: (settings) => AppPageRoute(
            builder: (context) => notFirstUse
                ? (appdata.settings[13] == "1"
                    ? const AuthPage()
                    : const MainPage())
                : const WelcomePage(),
          ),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('zh', 'TW'),
            Locale('en', 'US'),
          ],
          builder: (context, widget) {
            ErrorWidget.builder = (details) {
              LogManager.addLog(
                LogLevel.error,
                "Unhandled Exception",
                "${safeNetworkError(details.exception)}\n${details.stack}",
              );
              unawaited(LogManager.flush());
              return Material(
                child: Center(child: Text(details.exception.toString())),
              );
            };
            if (widget != null) {
              widget = IwaraWebBridgeHost(child: OverlayWidget(widget));
              if (App.isDesktop) {
                widget = AppShortcuts(
                  child: WindowFrame(widget),
                );
              }
              return _SystemUiProvider(widget);
            }
            throw ('widget is null');
          },
        );
      },
    );
  }
}

class _SystemUiProvider extends StatelessWidget {
  const _SystemUiProvider(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context) {
    var brightness = Theme.of(context).brightness;
    SystemUiOverlayStyle systemUiStyle;
    if (brightness == Brightness.light) {
      systemUiStyle = SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      );
    } else {
      systemUiStyle = SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemUiStyle,
      child: child,
    );
  }
}
