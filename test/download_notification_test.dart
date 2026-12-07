import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
  void Function(DownloadForegroundEvent)? listener;

  @override
  Future<String?> open() async {
    order.add('native.open');
    return _session;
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
      'successful foreground start and update never show or cancel the shared local ID',
      () async {
    await notifications.init();
    await notifications.updateDownloadProgress(_progress());
    await notifications.updateDownloadProgress(_progress(1));
    await notifications.updateDownloadProgress(null);
    expect(order, [
      'plugin.initialize',
      'native.open',
      'native.start',
      'native.update',
      'native.stop'
    ]);
    expect(pluginCalls.where((call) => call.method != 'initialize'), isEmpty);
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
      'native.start',
      'native.stop',
      'plugin.initialize',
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
    expect(order, ['native.open', 'native.start', 'native.stop']);
    expect(pluginCalls, isEmpty);
    expect(await notifications.closeDownloadProgress(), isFalse);
  });

  test('notification permission rejection does not gate foreground commands',
      () async {
    pluginReply = (_) async => false;
    await notifications.init();
    await notifications.updateDownloadProgress(_progress());
    expect(order, ['plugin.initialize', 'native.open', 'native.start']);
  });

  test('ordinary cleanup never invokes cancelAll or cancels ID 72382',
      () async {
    await notifications.updateDownloadProgress(_progress());
    await notifications.cancelOrdinaryNotifications();
    final cancelled = pluginCalls.where((call) => call.method == 'cancel');
    expect(cancelled.map((call) => call.arguments['id']), [1145140, 51515568]);
    expect(pluginCalls.where((call) => call.method == 'cancelAll'), isEmpty);
    expect(order.where((call) => call == 'native.stop'), isEmpty);
  });

  test('fallback cancellation failure prevents a new native promotion',
      () async {
    port.control = (method) async => method != 'start';
    await notifications.updateDownloadProgress(_progress());
    await notifications.updateDownloadProgress(null);
    port.control = null;
    // Recreate a visible fallback, then fail its removal during stop/resume.
    port.control = (method) async => method != 'start';
    await notifications.updateDownloadProgress(_progress());
    pluginReply = (call) async {
      if (call.method == 'cancel') {
        throw PlatformException(code: 'cancel_failed');
      }
      return true;
    };
    await notifications.updateDownloadProgress(null);
    port.control = null;
    final starts = order.where((call) => call == 'native.start').length;
    await notifications.updateDownloadProgress(_progress());
    expect(order.where((call) => call == 'native.start').length, starts);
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
    expect(order, ['native.open', 'native.start', 'native.stop']);
    expect(port.listener, isNull);
  });
}
