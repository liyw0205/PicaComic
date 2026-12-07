import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/tools/download_foreground_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pica_comic/download_foreground');
  const session = 'bb1fbbbd-3461-466c-b1af-696cc9024f64';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final stamp = DownloadForegroundStamp(session: session, revision: 1, run: 1);
  final progress = DownloadForegroundProgress(
      completed: 0, total: 0, title: 'Preparing', content: 'Tasks');
  final calls = <MethodCall>[];
  dynamic response;
  late DownloadForegroundPlatform platform;

  setUp(() {
    calls.clear();
    response = true;
    platform = DownloadForegroundPlatform(supported: true);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return response;
    });
  });
  tearDown(() {
    platform.stopListeningForEvents();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<ByteData?> send(MethodCall call) async {
    final reply = Completer<ByteData?>();
    await messenger.handlePlatformMessage(
        channel.name, channel.codec.encodeMethodCall(call), reply.complete);
    return reply.future;
  }

  test('unsupported platform does not register events or invoke native code',
      () async {
    platform = DownloadForegroundPlatform(supported: false);
    expect(await platform.open(), isNull);
    expect(await platform.start(stamp, progress), isFalse);
    expect(await platform.update(stamp, progress), isFalse);
    expect(await platform.stop(stamp), isFalse);
    platform.listenForEvents((_) => fail('Unsupported platform event'));
    expect(await send(const MethodCall('event')), isNull);
    expect(calls, isEmpty);
  });

  test('open returns only a canonical session and sends no application data',
      () async {
    response = session;
    expect(await platform.open(), session);
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, isNull);
    response = null;
    expect(await platform.open(), isNull);
    for (final value in [1, true, [], {}, '', session.toUpperCase()]) {
      response = value;
      await expectLater(platform.open(), throwsFormatException);
    }
  });

  test('explicit start/update/stop carry typed bounded snapshots and stamps',
      () async {
    expect(await platform.start(stamp, progress), isTrue);
    expect(await platform.update(stamp, progress), isTrue);
    expect(await platform.stop(stamp), isTrue);
    expect(calls.map((call) => call.method), ['start', 'update', 'stop']);
    expect(
        calls[0].arguments, {...stamp.toMap(), 'progress': progress.toMap()});
    expect(calls[1].arguments, calls[0].arguments);
    expect(calls[2].arguments, stamp.toMap());
    response = false;
    expect(await platform.start(stamp, progress), isFalse);
    expect(await platform.update(stamp, progress), isFalse);
    expect(await platform.stop(stamp), isFalse);
  });

  test('run zero is allowed for idle stop but cannot start or update',
      () async {
    final idle = DownloadForegroundStamp(session: session, revision: 2, run: 0);
    await expectLater(platform.start(idle, progress), throwsFormatException);
    await expectLater(platform.update(idle, progress), throwsFormatException);
    expect(calls, isEmpty);
    expect(await platform.stop(idle), isTrue);
  });

  test('control acknowledgements reject malformed replies', () async {
    for (final value in [null, 1, 'true', [], {}]) {
      response = value;
      await expectLater(platform.start(stamp, progress), throwsFormatException);
      await expectLater(
          platform.update(stamp, progress), throwsFormatException);
      await expectLater(platform.stop(stamp), throwsFormatException);
    }
  });

  test('platform errors and missing plugin are not successful promotions',
      () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'foreground_start_rejected');
    });
    await expectLater(
        platform.start(stamp, progress), throwsA(isA<PlatformException>()));
    messenger.setMockMethodCallHandler(channel, null);
    await expectLater(platform.open(), throwsA(isA<MissingPluginException>()));
    await expectLater(
        platform.stop(stamp), throwsA(isA<MissingPluginException>()));
  });

  test('native calls have a bounded wait and late replies do not retry',
      () async {
    final gate = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return gate.future;
    });
    platform = DownloadForegroundPlatform(
        supported: true, timeout: const Duration(milliseconds: 20));
    await expectLater(
        platform.start(stamp, progress), throwsA(isA<TimeoutException>()));
    gate.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, 1);
    expect(() => DownloadForegroundPlatform(timeout: Duration.zero),
        throwsArgumentError);
  });

  test('events are typed, reject unknown commands and detach on close',
      () async {
    final events = <DownloadForegroundEvent>[];
    platform.listenForEvents(events.add);
    final reply = await send(const MethodCall(
        'event', {'session': session, 'run': 1, 'reason': 'timeout'}));
    expect(channel.codec.decodeEnvelope(reply!), isNull);
    expect(events.single.run, 1);
    expect(events.single.reason, DownloadForegroundEventReason.timeout);
    expect(await send(const MethodCall('unknown')), isNull);
    for (final value in [
      null,
      [],
      {'session': session, 'run': 1, 'reason': 'other'}
    ]) {
      final invalid = await send(MethodCall('event', value));
      expect(() => channel.codec.decodeEnvelope(invalid!),
          throwsA(isA<PlatformException>()));
    }
    expect(events.length, 1);
    platform.stopListeningForEvents();
    platform.stopListeningForEvents();
    expect(await send(const MethodCall('event')), isNull);
  });
}
