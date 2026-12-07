import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/download_foreground_launch_controller.dart';
import 'package:pica_comic/tools/download_foreground_platform.dart';

class _Platform extends DownloadForegroundLaunchPlatform {
  _Platform() : super(supported: true);
  bool pending = false;
  int takes = 0;
  void Function()? available;
  Future<bool> Function()? onTake;
  @override
  Future<bool> take() async {
    takes++;
    if (onTake != null) return await onTake!();
    final result = pending;
    pending = false;
    return result;
  }

  @override
  void listen(void Function() onAvailable) => available = onAvailable;
  @override
  void stopListening() => available = null;
  void click() {
    pending = true;
    available?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('pica_comic/download_foreground_launch');
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  group('native launch channel', () {
    late DownloadForegroundLaunchPlatform platform;
    dynamic response;
    final calls = <MethodCall>[];
    setUp(() {
      platform = DownloadForegroundLaunchPlatform(supported: true);
      response = true;
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return response;
      });
    });
    tearDown(() {
      platform.stopListening();
      messenger.setMockMethodCallHandler(channel, null);
    });
    Future<ByteData?> send(MethodCall call) async {
      final reply = Completer<ByteData?>();
      await messenger.handlePlatformMessage(
          channel.name, channel.codec.encodeMethodCall(call), reply.complete);
      return reply.future;
    }

    test('takes a boolean with no payload and rejects malformed replies',
        () async {
      expect(await platform.take(), isTrue);
      expect(calls.single.arguments, isNull);
      expect(calls.single.method, 'take');
      response = false;
      expect(await platform.take(), isFalse);
      for (final value in [null, 1, 'true', {}, []]) {
        response = value;
        await expectLater(platform.take(), throwsFormatException);
      }
    });
    test(
        'signals reject extra data and detach without touching progress channel',
        () async {
      var signals = 0;
      platform.listen(() => signals++);
      final valid = await send(const MethodCall('available'));
      expect(channel.codec.decodeEnvelope(valid!), isNull);
      expect(signals, 1);
      final invalid =
          await send(const MethodCall('available', {'target': '/untrusted'}));
      expect(() => channel.codec.decodeEnvelope(invalid!),
          throwsA(isA<PlatformException>()));
      expect(signals, 1);
      expect(await send(const MethodCall('start')), isNull);
      platform.stopListening();
      expect(await send(const MethodCall('available')), isNull);
    });
    test('unsupported platforms do no native work; take waits are bounded',
        () async {
      platform = DownloadForegroundLaunchPlatform(supported: false);
      expect(await platform.take(), isFalse);
      platform.listen(() => fail('Unexpected unsupported event'));
      expect(await send(const MethodCall('available')), isNull);
      expect(calls, isEmpty);
      final gate = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (_) => gate.future);
      platform = DownloadForegroundLaunchPlatform(
          supported: true, timeout: const Duration(milliseconds: 20));
      await expectLater(platform.take(), throwsA(isA<TimeoutException>()));
      gate.complete(true);
      expect(() => DownloadForegroundLaunchPlatform(timeout: Duration.zero),
          throwsArgumentError);
    });
  });

  group('launch consumption', () {
    late _Platform platform;
    late DownloadForegroundLaunchController controller;
    bool ready = false;
    bool local = false;
    int opens = 0;
    Future<bool> Function()? onOpen;
    setUp(() {
      platform = _Platform();
      ready = false;
      local = false;
      opens = 0;
      onOpen = null;
      controller = DownloadForegroundLaunchController(
          platform: platform,
          isReady: () => ready,
          takeLocal: () {
            final value = local;
            local = false;
            return value;
          },
          open: () async {
            opens++;
            return await onOpen?.call() ?? true;
          });
    });
    tearDown(() => controller.close());
    test('cold click remains native until startup and authentication are ready',
        () async {
      platform.click();
      controller.start();
      controller.start();
      await flush();
      expect(platform.pending, isTrue);
      expect(platform.takes, 0);
      expect(opens, 0);
      ready = true;
      controller.readinessChanged();
      await flush();
      expect(platform.pending, isFalse);
      expect(opens, 1);
      controller.readinessChanged();
      await flush();
      expect(opens, 1);
    });
    test(
        'auth or background change during native take defers the consumed click',
        () async {
      ready = true;
      final gate = Completer<bool>();
      platform.onTake = () => gate.future;
      controller.start();
      ready = false;
      gate.complete(true);
      await flush();
      expect(opens, 0);
      platform.onTake = null;
      ready = true;
      controller.readinessChanged();
      await flush();
      expect(opens, 1);
    });
    test('1000 signals during a pending take remain bounded and open once',
        () async {
      ready = true;
      final gate = Completer<bool>();
      platform.onTake = () => gate.future;
      controller.start();
      for (var i = 0; i < 1000; i++) {
        platform.available?.call();
      }
      expect(platform.takes, 1);
      platform.onTake = null;
      gate.complete(true);
      await flush();
      expect(opens, 1);
      expect(platform.takes, 2);
    });
    test('a deferred navigation waits for readiness instead of spinning',
        () async {
      ready = true;
      platform.pending = true;
      onOpen = () async => false;
      controller.start();
      await flush();
      expect(opens, 1);
      await flush();
      expect(opens, 1);
      onOpen = null;
      controller.readinessChanged();
      await flush();
      expect(opens, 2);
    });
    test(
        'local fallback clicks are consumed only when ready and merge with native clicks',
        () async {
      local = true;
      platform.pending = true;
      controller.start();
      await flush();
      expect(local, isTrue);
      expect(opens, 0);
      ready = true;
      controller.readinessChanged();
      await flush();
      expect(opens, 1);
      expect(local, isFalse);
    });
    test(
        'missing native bridge cannot prevent a trusted local notification click',
        () async {
      ready = true;
      local = true;
      platform.onTake = () async => throw MissingPluginException();
      controller.start();
      await flush();
      expect(opens, 1);
    });
    test('close waits for in-flight take and never navigates from a late reply',
        () async {
      ready = true;
      final gate = Completer<bool>();
      platform.onTake = () => gate.future;
      controller.start();
      final closing = controller.close();
      expect(controller.close(), same(closing));
      expect(platform.available, isNull);
      var closed = false;
      closing.then((_) => closed = true);
      await flush();
      expect(closed, isFalse);
      gate.complete(true);
      await closing;
      expect(opens, 0);
      controller.start();
      controller.readinessChanged();
      await flush();
      expect(opens, 0);
    });
    test('open failures do not become uncontrolled navigation retries',
        () async {
      ready = true;
      platform.pending = true;
      onOpen = () async => throw StateError('navigation failed');
      controller.start();
      await flush();
      controller.readinessChanged();
      await flush();
      expect(opens, 1);
    });
  });
}
