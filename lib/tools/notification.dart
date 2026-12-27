import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/foundation/download_foreground_coordinator.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/tools/download_foreground_platform.dart';
import 'package:pica_comic/tools/translations.dart';
import '../foundation/app.dart';
import '../network/network_logging.dart';

class Notifications {
  Notifications({DownloadForegroundPort? foregroundPort, bool? enabled})
      : _foregroundPort = foregroundPort,
        _enabled = enabled ?? (App.isAndroid || App.isIOS);

  final DownloadForegroundPort? _foregroundPort;
  final bool _enabled;
  bool get enabled => _enabled;
  FlutterLocalNotificationsPlugin? flutterLocalNotificationsPlugin;
  final progressId = 72382;
  Future<void>? _initialization;
  bool _initialized = false;
  DownloadForegroundCoordinator? _downloadForeground;
  FutureOr<void> Function()? _downloadTimeout;
  int _downloadOwner = 0;
  bool _downloadClosed = false;
  Future<bool>? _downloadClosing;
  bool _pendingLaunch = false;
  void Function()? _launchListener;
  Future<void>? _launchDetails;
  bool _launchCaptured = false;
  final Set<String> _loggedFallbackWarnings = {};

  int acquireDownloadProgress() => ++_downloadOwner;

  Future<void> initializeDownloadProgress(int owner) async {
    if (!_enabled || owner != _downloadOwner) return;
    final closing = _downloadClosing;
    if (closing != null) {
      await closing;
      if (owner != _downloadOwner) return;
      _downloadForeground = null;
      _downloadClosing = null;
    }
    _downloadClosed = false;
    await _foreground.initialize();
  }

  void listenForDownloadLaunches(void Function() listener) {
    _launchListener = listener;
    if (_pendingLaunch) listener();
  }

  void stopListeningForDownloadLaunches(void Function() listener) {
    if (identical(_launchListener, listener)) _launchListener = null;
  }

  bool takeDownloadLaunch() {
    final pending = _pendingLaunch;
    _pendingLaunch = false;
    return pending;
  }

  Future<void> captureDownloadLaunch() {
    if (_launchCaptured) return Future.value();
    final running = _launchDetails;
    if (running != null) return running;
    late final Future<void> operation;
    operation = _captureDownloadLaunch().whenComplete(() {
      if (identical(_launchDetails, operation)) _launchDetails = null;
    });
    return _launchDetails = operation;
  }

  Future<void> _captureDownloadLaunch() async {
    if (!_enabled) return;
    await init();
    if (!_initialized) return;
    try {
      final details = await flutterLocalNotificationsPlugin!
          .getNotificationAppLaunchDetails();
      _launchCaptured = true;
      final response = details?.notificationResponse;
      if (details?.didNotificationLaunchApp == true && response != null) {
        _offerLaunch(response.id, response.payload);
      }
    } catch (error, stack) {
      _logFailure('Read notification launch', error, stack);
    }
  }

  void _offerLaunch(int? id, String? payload) {
    if (!_enabled ||
        (id != progressId && id != 1145140) ||
        (payload != null && payload != 'item x')) {
      return;
    }
    _pendingLaunch = true;
    _launchListener?.call();
  }

  Future<bool?> requestPermission() async {
    try {
      if (App.isAndroid) {
        return await flutterLocalNotificationsPlugin!
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()!
            .requestNotificationsPermission();
      } else if (App.isIOS) {
        return await flutterLocalNotificationsPlugin
            ?.resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(
              alert: true,
              badge: true,
              sound: true,
            );
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<void> init() {
    if (_initialized || !_enabled) return Future<void>.value();
    final running = _initialization;
    if (running != null) return running;
    late final Future<void> operation;
    operation = _init().whenComplete(() {
      if (identical(_initialization, operation)) _initialization = null;
    });
    return _initialization = operation;
  }

  Future<void> _init() async {
    if (!_enabled) return;
    flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@drawable/notification');
    final DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings(
            onDidReceiveLocalNotification: onDidReceiveLocalNotification);
    InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );
    try {
      final result = await flutterLocalNotificationsPlugin!.initialize(
          initializationSettings,
          onDidReceiveNotificationResponse: onDidReceiveNotificationResponse);
      _initialized = result != false;
    } catch (e, s) {
      _logFailure('Initialize', e, s);
    }
  }

  // Plugin callbacks are typed as void Function(...). Keep this boundary
  // synchronous; all work here is synchronous as well.
  void onDidReceiveNotificationResponse(
      NotificationResponse notificationResponse) {
    _offerLaunch(notificationResponse.id, notificationResponse.payload);
  }

  void onDidReceiveLocalNotification(
      int id, String? title, String? body, String? payload) {
    _offerLaunch(id, payload);
  }

  Future<void> updateDownloadProgress(DownloadForegroundProgress? progress,
      {FutureOr<void> Function()? onTimeout}) {
    if (!_enabled ||
        _downloadClosed ||
        (progress == null && _downloadForeground == null)) {
      return Future<void>.value();
    }
    _downloadTimeout = progress == null ? null : onTimeout;
    return _foreground.request(progress);
  }

  DownloadForegroundCoordinator get _foreground =>
      _downloadForeground ??= DownloadForegroundCoordinator(
        port: _foregroundPort ?? DownloadForegroundPlatform(),
        showFallback: _showDownloadFallback,
        clearFallback: _clearDownloadFallback,
        onTimeout: (_) => _downloadTimeout?.call(),
        onError: (error, stack) =>
            _logFailure('Download foreground', error, stack),
        clearStaleNotification: true,
      );

  Future<bool> closeDownloadProgress({int? owner}) {
    if (owner != null && owner != _downloadOwner) return Future.value(true);
    _downloadClosed = true;
    _downloadTimeout = null;
    return _downloadClosing ??=
        _downloadForeground?.close() ?? Future.value(true);
  }

  Future<void> _showDownloadFallback(
      DownloadForegroundProgress progress) async {
    try {
      await init();
    } on PlatformException catch (error) {
      _logFallbackWarningOnce('init-show', 'Initialize notification', error);
      return;
    }
    final plugin = flutterLocalNotificationsPlugin;
    if (!_initialized || plugin == null) {
      _logFallbackWarningOnce('uninitialized-show', 'Show download fallback',
          StateError('Notifications are not initialized'));
      return;
    }
    AndroidNotificationDetails androidNotificationDetails =
        AndroidNotificationDetails('download', '下载漫画'.tl,
            channelDescription: '显示下载进度'.tl,
            importance: Importance.low,
            priority: Priority.low,
            showProgress: true,
            maxProgress: progress.total,
            progress: progress.completed,
            indeterminate: progress.total == 0,
            ongoing: true,
            onlyAlertOnce: true,
            autoCancel: false);
    DarwinNotificationDetails ios = const DarwinNotificationDetails(
        presentSound: false,
        presentAlert: false,
        presentBadge: false,
        presentBanner: false);
    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    try {
      await plugin.show(
          progressId, progress.title, progress.content, notificationDetails,
          payload: 'item x');
    } on PlatformException catch (error) {
      _logFallbackWarningOnce('show', 'Show download fallback', error);
    }
  }

  Future<void> _clearDownloadFallback() async {
    try {
      await init();
    } on PlatformException catch (error) {
      _logFallbackWarningOnce('init-clear', 'Initialize notification', error);
      return;
    }
    final plugin = flutterLocalNotificationsPlugin;
    // Cancelling an unshown fallback is idempotent. When the plugin failed to
    // initialize there is no fallback notification owned by this instance.
    if (!_initialized || plugin == null) return;
    try {
      await plugin.cancel(progressId);
    } on PlatformException catch (error) {
      _logFallbackWarningOnce('cancel', 'Clear download fallback', error);
    }
  }

  void _logFallbackWarningOnce(String key, String operation, Object error) {
    if (!_loggedFallbackWarnings.add(key)) return;
    final detail = error is PlatformException
        ? '${error.runtimeType}(${error.code})'
        : error.runtimeType.toString();
    LogManager.addLog(
      LogLevel.warning,
      'Notifications',
      '$operation failed: $detail',
    );
  }

  Future<void> cancelOrdinaryNotifications() async {
    if (!_enabled) return;
    try {
      await init();
    } on PlatformException {
      // Notification service unavailable on this ROM; cancelling is best-effort.
      return;
    }
    // ID 72382 belongs to the active download service or its fallback.
    for (final id in [1145140, 51515568]) {
      try {
        await flutterLocalNotificationsPlugin!.cancel(id);
      } on PlatformException {
        // Cancelling an unregistered/stale notification ID is idempotent; some
        // Android ROMs still answer with PlatformException(error).
      } catch (e, s) {
        _logFailure('Cancel notification', e, s);
      }
    }
  }

  Future<void> sendNotification(String title, String content) async {
    if (!_enabled) return;
    AndroidNotificationDetails androidNotificationDetails =
        const AndroidNotificationDetails(
      'PicaComic',
      'notification',
      channelDescription: 'notification',
      importance: Importance.max,
      priority: Priority.max,
    );
    DarwinNotificationDetails ios = const DarwinNotificationDetails();
    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    try {
      await flutterLocalNotificationsPlugin!.show(
          1145140, title, content, notificationDetails,
          payload: 'item x');
    } catch (e, s) {
      _logFailure('Notification', e, s);
    }
  }

  Future<void> sendUnimportantNotification(String title, String content) async {
    if (!_enabled) return;
    AndroidNotificationDetails androidNotificationDetails =
        const AndroidNotificationDetails(
      'punchIN',
      '打卡',
      channelDescription: '打卡',
      importance: Importance.low,
      priority: Priority.low,
    );

    DarwinNotificationDetails ios = const DarwinNotificationDetails(
        presentAlert: false, presentSound: false, presentBadge: false);

    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    try {
      await flutterLocalNotificationsPlugin!.show(
          51515568, title, content, notificationDetails,
          payload: 'item y');
    } catch (e, s) {
      _logFailure('Unimportant notification', e, s);
    }
  }

  void _logFailure(String operation, Object error, StackTrace stack) {
    LogManager.addLog(
      LogLevel.warning,
      'Notifications',
      '$operation failed: ${safeNetworkError(error)}\n$stack',
    );
  }
}
