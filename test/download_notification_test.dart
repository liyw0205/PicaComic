import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/translations.dart';

const _session = 'bb1fbbbd-3461-466c-b1af-696cc9024f64';

DownloadForegroundProgress _progress([int completed = 0, int total = 10]) =>
    DownloadForegroundProgress(
        completed: completed, total: total, title: 'Downloading', content: '1');

class _Port implements DownloadForegroundPort {
  _Port(this.order);
  final List<String> order;
  @override
  bool supported = true;
  final calls = <DownloadForegroundStamp>[];
  Future<bool> Function(String)? control;
  Future<String?> Function()? opening;
  void Function(DownloadForegroundEvent)? listener;

  @override
  Future<String?> open() async {
    order.add('native.open');
    return opening == null ? _session : await opening!();
  }

  Future<bool> _call(String method, DownloadForegroundStamp stamp) async {
    order.add('native.$method');
    calls.add(stamp);
    return await control?.call(method) ?? true;
  }

  @override
  Future<bool> start(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _call('start', stamp);
  @override
  Future<bool> update(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _call('update', stamp);
  @override
  Future<bool> stop(DownloadForegroundStamp stamp) => _call('stop', stamp);
  @override
  void listenForEvents(void Function(DownloadForegroundEvent) onEvent) =>
      listener = onEvent;
  @override
  void stopListeningForEvents() => listener = null;

  void timeout(int run) => listener?.call(DownloadForegroundEvent(
      session: _session,
      run: run,
      reason: DownloadForegroundEventReason.timeout));
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  AppTranslation.translations = const {};
  late List<String> order;
  late List<MethodCall> pluginCalls;
  late _Port port;
  late Notifications notifications;
  Future<dynamic> Function(MethodCall)? pluginReply;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    order = [];
    pluginCalls = [];
    pluginReply = null;
    port = _Port(order);
    notifications = Notifications(foregroundPort: port, enabled: true);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      pluginCalls.add(call);
      order.add('plugin.${call.method}');
      return pluginReply == null ? true : await pluginReply!(call);
    });
  });

  tearDown(() async {
    port.control = null;
    pluginReply = null;
    await notifications.closeDownloadProgress();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
      'idle bootstrap confirms session replacement before clearing stale progress',
      () async {
    final owner = notifications.acquireDownloadProgress();
    await notifications.initializeDownloadProgress(owner);
    expect(order,
        ['native.open', 'native.stop', 'plugin.initialize', 'plugin.cancel']);
    expect(pluginCalls.last.arguments['id'], 72382);
    expect(order.contains('native.start'), isFalse);
    await notifications.initializeDownloadProgress(owner);
    expect(order.where((call) => call == 'native.open').length, 1);
  });

  test(
      'unconfirmed bootstrap cannot cancel or overwrite the previous notification',
      () async {
    port.opening = () async => null;
    final owner = notifications.acquireDownloadProgress();
    await notifications.initializeDownloadProgress(owner);
    await notifications.updateDownloadProgress(_progress());
    expect(pluginCalls, isEmpty);
    expect(await notifications.closeDownloadProgress(owner: owner), isFalse);
  });

  test(
      'new progress during bootstrap cancels stale local ID before its only promotion',
      () async {
    final gate = Completer<String?>();
    port.opening = () => gate.future;
    final owner = notifications.acquireDownloadProgress();
    final startup = notifications.initializeDownloadProgress(owner);
    final progress = notifications.updateDownloadProgress(_progress());
    gate.complete(_session);
    await startup;
    await progress;
    expect(order,
        ['native.open', 'plugin.initialize', 'plugin.cancel', 'native.start']);
  });

  test('obsolete app owner cannot close a replacement app notification',
      () async {
    final oldOwner = notifications.acquireDownloadProgress();
    await notifications.initializeDownloadProgress(oldOwner);
    await notifications.closeDownloadProgress(owner: oldOwner);
    final newOwner = notifications.acquireDownloadProgress();
    await notifications.initializeDownloadProgress(newOwner);
    await notifications.updateDownloadProgress(_progress());
    final count = order.length;
    expect(await notifications.closeDownloadProgress(owner: oldOwner), isTrue);
    expect(order.length, count);
  });

  test(
      'rebind waits for old promotion and close before opening another session',
      () async {
    final oldOwner = notifications.acquireDownloadProgress();
    final gate = Completer<bool>();
    port.control =
        (method) => method == 'start' ? gate.future : Future.value(true);
    final progress = notifications.updateDownloadProgress(_progress());
    await Future<void>.delayed(Duration.zero);
    final closing = notifications.closeDownloadProgress(owner: oldOwner);
    final newOwner = notifications.acquireDownloadProgress();
    final startup = notifications.initializeDownloadProgress(newOwner);
    await Future<void>.delayed(Duration.zero);
    expect(order.where((call) => call == 'native.open').length, 1);
    gate.complete(true);
    await progress;
    await closing;
    await startup;
    expect(order.where((call) => call == 'native.open').length, 2);
    expect(order.indexOf('native.stop'),
        lessThan(order.lastIndexOf('native.open')));
  });

  test(
      'cold local notification launch is read once and remains queued before navigation binds',
      () async {
    pluginReply =
        (call) async => call.method == 'getNotificationAppLaunchDetails'
            ? {
                'notificationLaunchedApp': true,
                'notificationResponse': {
                  'notificationId': 72382,
                  'notificationResponseType': 0,
                  'payload': 'item x'
                }
              }
            : true;
    await notifications.captureDownloadLaunch();
    var signals = 0;
    notifications.listenForDownloadLaunches(() => signals++);
    expect(signals, 1);
    expect(notifications.takeDownloadLaunch(), isTrue);
    expect(notifications.takeDownloadLaunch(), isFalse);
    await notifications.captureDownloadLaunch();
    expect(
        pluginCalls
            .where((call) => call.method == 'getNotificationAppLaunchDetails')
            .length,
        1);
  });

  test(
      'hot callbacks accept only known download notifications and consume once',
      () {
    var signals = 0;
    void current() => signals++;
    void obsolete() => fail('Obsolete launch listener');
    notifications.listenForDownloadLaunches(obsolete);
    notifications.listenForDownloadLaunches(current);
    notifications.stopListeningForDownloadLaunches(obsolete);
    for (final id in [51515568, 123, null]) {
      notifications.onDidReceiveNotificationResponse(NotificationResponse(
          id: id,
          payload: 'item x',
          notificationResponseType:
              NotificationResponseType.selectedNotification));
    }
    notifications.onDidReceiveLocalNotification(72382, '', '', 'untrusted');
    expect(signals, 0);
    notifications.onDidReceiveLocalNotification(1145140, '', '', 'item x');
    expect(signals, 1);
    expect(notifications.takeDownloadLaunch(), isTrue);
    expect(notifications.takeDownloadLaunch(), isFalse);
    notifications.stopListeningForDownloadLaunches(current);
  });

  test(
      'concurrent initialization waits for one plugin call and retains success',
      () async {
    final gate = Completer<bool>();
    pluginReply = (_) => gate.future;
    final first = notifications.init();
    final second = notifications.init();
    expect(second, same(first));
    gate.complete(true);
    await first;
    await notifications.init();
    expect(pluginCalls.map((call) => call.method), ['initialize']);
  });

  test(
      'failed plugin initialization remains retryable for fallback notifications',
      () async {
    port.supported = false;
    pluginReply = (_) async => false;
    await notifications.init();
    pluginReply = (_) async => true;
    await notifications.updateDownloadProgress(_progress());
    expect(order, ['plugin.initialize', 'plugin.initialize', 'plugin.show']);
  });

  test(
      'startup clears stale local ID before promotion and never cancels it while active',
      () async {
    await notifications.init();
    await notifications.updateDownloadProgress(_progress());
    await notifications.updateDownloadProgress(_progress(1));
    await notifications.updateDownloadProgress(null);
    expect(order, [
      'plugin.initialize',
      'native.open',
      'plugin.cancel',
      'native.start',
      'native.update',
      'native.stop'
    ]);
    expect(pluginCalls.map((call) => call.method), ['initialize', 'cancel']);
    expect(pluginCalls.last.arguments['id'], 72382);
  });

  test(
      'unsupported platform uses original low priority indeterminate notification',
      () async {
    port.supported = false;
    await notifications.updateDownloadProgress(_progress(4, 0));
    final show = pluginCalls.singleWhere((call) => call.method == 'show');
    expect(show.arguments['id'], 72382);
    final android = show.arguments['platformSpecifics'];
    expect(android['channelId'], 'download');
    expect(android['showProgress'], isTrue);
    expect(android['indeterminate'], isTrue);
    expect(android['progress'], 4);
    expect(android['maxProgress'], 0);
    expect(android['ongoing'], isTrue);
    await notifications.updateDownloadProgress(null);
    expect(pluginCalls.last.method, 'cancel');
    expect(pluginCalls.last.arguments['id'], 72382);
    expect(port.calls, isEmpty);
  });

  test(
      'background launch rejection falls back only after confirmed native stop',
      () async {
    port.control = (method) async {
      if (method == 'start') {
        throw PlatformException(code: 'background_restricted');
      }
      return true;
    };
    await notifications.updateDownloadProgress(_progress());
    expect(order, [
      'native.open',
      'plugin.initialize',
      'plugin.cancel',
      'native.start',
      'native.stop',
      'plugin.show'
    ]);
    await notifications.updateDownloadProgress(_progress(1));
    expect(order.where((call) => call == 'native.start').length, 1);
    expect(order.where((call) => call == 'plugin.show').length, 2);
  });

  test(
      'unconfirmed native stop cannot overwrite or cancel foreground notification',
      () async {
    port.control = (_) async => false;
    await notifications.updateDownloadProgress(_progress());
    expect(order, [
      'native.open',
      'plugin.initialize',
      'plugin.cancel',
      'native.start',
      'native.stop'
    ]);
    expect(pluginCalls.where((call) => call.method == 'show'), isEmpty);
    expect(await notifications.closeDownloadProgress(), isFalse);
  });

  test(
      'native start does not request or depend on local notification permission',
      () async {
    pluginReply =
        (call) async => call.method != 'requestNotificationsPermission';
    await notifications.init();
    await notifications.updateDownloadProgress(_progress());
    expect(order,
        ['plugin.initialize', 'native.open', 'plugin.cancel', 'native.start']);
  });

  test('ordinary cleanup never invokes cancelAll or cancels ID 72382',
      () async {
    await notifications.updateDownloadProgress(_progress());
    pluginCalls.clear();
    await notifications.cancelOrdinaryNotifications();
    final cancelled = pluginCalls.where((call) => call.method == 'cancel');
    expect(cancelled.map((call) => call.arguments['id']), [1145140, 51515568]);
    expect(pluginCalls.where((call) => call.method == 'cancelAll'), isEmpty);
    expect(order.where((call) => call == 'native.stop'), isEmpty);
  });

  test(
      'fallback cancel PlatformException is idempotent and never blocks promotion or close',
      () async {
    port.supported = false;
    await notifications.updateDownloadProgress(_progress());
    expect(pluginCalls.where((call) => call.method == 'show'), hasLength(1));

    pluginReply = (call) async {
      if (call.method == 'cancel') {
        throw PlatformException(code: 'cancel_failed');
      }
      return true;
    };
    await notifications.updateDownloadProgress(null);
    await notifications.updateDownloadProgress(_progress());
    await notifications.updateDownloadProgress(null);
    // Exactly one cancel per fallback cycle, never repeated on the same state.
    expect(pluginCalls.where((call) => call.method == 'cancel').length, 2);

    pluginReply = null;
    port.supported = true;
    await notifications.updateDownloadProgress(_progress(2));
    expect(order, contains('native.start'));
    expect(await notifications.closeDownloadProgress(), isTrue);
  });

  test('uninitialized plugin clear fallback is idempotent and recovers cleanly',
      () async {
    port.supported = false;
    pluginReply = (call) async {
      if (call.method == 'initialize') return false;
      throw PlatformException(code: 'not_initialized');
    };
    await notifications.updateDownloadProgress(_progress());
    await notifications.updateDownloadProgress(null);
    expect(pluginCalls.where((call) => call.method == 'cancel'), isEmpty);

    pluginReply = null;
    port.supported = true;
    await notifications.updateDownloadProgress(_progress(1));
    expect(order, contains('native.start'));
    expect(await notifications.closeDownloadProgress(), isTrue);
  });

  test('late old timeout cannot invoke the resumed queue callback', () async {
    var oldPauses = 0;
    var newPauses = 0;
    await notifications.updateDownloadProgress(_progress(), onTimeout: () {
      oldPauses++;
    });
    final oldRun = port.calls.last.run;
    await notifications.updateDownloadProgress(null);
    await notifications.updateDownloadProgress(_progress(), onTimeout: () {
      newPauses++;
    });
    port.timeout(oldRun);
    await Future<void>.delayed(Duration.zero);
    expect(oldPauses, 0);
    expect(newPauses, 0);
    port.timeout(port.calls.last.run);
    await Future<void>.delayed(Duration.zero);
    expect(newPauses, 1);
  });

  test('close waits for an in-flight promotion and removes its notification',
      () async {
    final gate = Completer<bool>();
    port.control =
        (method) => method == 'start' ? gate.future : Future.value(true);
    final update = notifications.updateDownloadProgress(_progress());
    await Future<void>.delayed(Duration.zero);
    var closed = false;
    final closing = notifications.closeDownloadProgress().then((value) {
      closed = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    gate.complete(true);
    await update;
    expect(await closing, isTrue);
    expect(order, [
      'native.open',
      'plugin.initialize',
      'plugin.cancel',
      'native.start',
      'native.stop'
    ]);
    expect(port.listener, isNull);
  });
}
