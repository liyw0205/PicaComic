import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/tools/history_widget_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pica_comic/history_widget');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  dynamic response;

  setUp(() {
    calls.clear();
    response = '/data/user/0/example/files/history_widget';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return response;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<ByteData?> send(MethodCall call) async {
    final reply = Completer<ByteData?>();
    await messenger.handlePlatformMessage(
        channel.name, channel.codec.encodeMethodCall(call), reply.complete);
    return reply.future;
  }

  test('unsupported platform does not call native code', () async {
    final platform = HistoryWidgetPlatform(supported: false);
    expect(await platform.directory(), isNull);
    expect(await platform.refresh(), isFalse);
    expect(await platform.takeLaunch(), isNull);
    platform.listenForLaunches(() => fail('Unsupported platform notification'));
    platform.stopListeningForLaunches();
    expect(calls, isEmpty);
  });

  test('directory comes only from native code, without shared-data arguments',
      () async {
    final directory = await HistoryWidgetPlatform(supported: true).directory();
    expect(directory!.path, response);
    expect(calls.single.method, 'directory');
    expect(calls.single.arguments, isNull);
  });

  test('directory rejects wrong types, relative, traversal and control paths',
      () async {
    for (final value in [
      null,
      1,
      false,
      '',
      '/',
      'history_widget',
      '/data/user/0/example/files/other',
      '/data/user/0/example/files/../history_widget',
      '/data/\u0000/history_widget',
      '/${List.filled(4096, 'a').join()}/history_widget',
    ]) {
      response = value;
      await expectLater(HistoryWidgetPlatform(supported: true).directory(),
          throwsFormatException);
    }
  });

  test('refresh returns native publication success or failure', () async {
    final platform = HistoryWidgetPlatform(supported: true);
    for (final value in [true, false]) {
      response = value;
      expect(await platform.refresh(), value);
    }
    expect(calls.map((call) => call.method), ['refresh', 'refresh']);
    expect(calls.every((call) => call.arguments == null), isTrue);
  });

  test('refresh rejects malformed replies instead of reporting success',
      () async {
    for (final value in [null, 'true', 1, <String, dynamic>{}]) {
      response = value;
      await expectLater(HistoryWidgetPlatform(supported: true).refresh(),
          throwsFormatException);
    }
  });

  test('platform failure remains observable to the updater', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'history_widget_error');
    });
    final platform = HistoryWidgetPlatform(supported: true);
    await expectLater(platform.directory(), throwsA(isA<PlatformException>()));
    await expectLater(platform.refresh(), throwsA(isA<PlatformException>()));
  });

  test('missing platform is not a successful empty publication', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final platform = HistoryWidgetPlatform(supported: true);
    await expectLater(
        platform.directory(), throwsA(isA<MissingPluginException>()));
    await expectLater(
        platform.refresh(), throwsA(isA<MissingPluginException>()));
  });

  test('take retrieves one typed event without forwarding history or options',
      () async {
    final platform = HistoryWidgetPlatform(supported: true);
    response = {
      'eventId': 'bb1fbbbd-3461-466c-b1af-696cc9024f64/1',
      'identity': {'type': 5, 'sourceKey': 'nhentai', 'target': '674565'},
    };
    final launch = await platform.takeLaunch();
    expect(launch!.identity.target, '674565');
    expect(launch.identity.sourceKey, 'nhentai');
    expect(calls.single.method, 'takeLaunch');
    expect(calls.single.arguments, isNull);
    response = null;
    expect(await platform.takeLaunch(), isNull);
  });

  test('take rejects malformed replies and preserves platform failures',
      () async {
    final platform = HistoryWidgetPlatform(supported: true);
    for (final value in [
      1,
      false,
      'id',
      [],
      {},
      {'eventId': '1'}
    ]) {
      response = value;
      await expectLater(platform.takeLaunch(), throwsFormatException);
    }
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'history_widget_error');
    });
    await expectLater(platform.takeLaunch(), throwsA(isA<PlatformException>()));
    messenger.setMockMethodCallHandler(channel, null);
    await expectLater(
        platform.takeLaunch(), throwsA(isA<MissingPluginException>()));
  });

  test('native availability is a payload-free notification, not a launch',
      () async {
    final platform = HistoryWidgetPlatform(supported: true);
    var notifications = 0;
    platform.listenForLaunches(() => notifications++);
    try {
      final reply = await send(const MethodCall('launchAvailable'));
      expect(channel.codec.decodeEnvelope(reply!), isNull);
      expect(notifications, 1);
      expect(calls, isEmpty);
      expect(await send(const MethodCall('unknown')), isNull);
      final invalid =
          await send(const MethodCall('launchAvailable', 'old-page'));
      expect(() => channel.codec.decodeEnvelope(invalid!),
          throwsA(isA<PlatformException>()));
      expect(notifications, 1);
    } finally {
      platform.stopListeningForLaunches();
    }
    expect(await send(const MethodCall('launchAvailable')), isNull);
    expect(notifications, 1);
  });

  test('replacing and restarting a listener does not retain old callbacks',
      () async {
    final platform = HistoryWidgetPlatform(supported: true);
    var oldNotifications = 0;
    var newNotifications = 0;
    platform.listenForLaunches(() => oldNotifications++);
    platform.listenForLaunches(() => newNotifications++);
    await send(const MethodCall('launchAvailable'));
    platform.stopListeningForLaunches();
    platform.stopListeningForLaunches();
    platform.listenForLaunches(() => newNotifications++);
    await send(const MethodCall('launchAvailable'));
    platform.stopListeningForLaunches();
    expect(oldNotifications, 0);
    expect(newNotifications, 2);
  });
}
