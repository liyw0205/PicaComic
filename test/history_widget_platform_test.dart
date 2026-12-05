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

  test('unsupported platform does not call native code', () async {
    final platform = HistoryWidgetPlatform(supported: false);
    expect(await platform.directory(), isNull);
    expect(await platform.refresh(), isFalse);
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
}
