import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/history_widget_launch.dart';
import 'package:pica_comic/foundation/history_widget_launch_controller.dart';
import 'package:pica_comic/tools/history_widget_platform.dart';

class _Platform extends HistoryWidgetPlatform {
  _Platform() : super(supported: true);
  HistoryWidgetLaunch? pending;
  void Function()? listener;
  Completer<void>? delay;
  Object? error;
  int takes = 0;

  @override
  void listenForLaunches(void Function() onAvailable) => listener = onAvailable;
  @override
  void stopListeningForLaunches() => listener = null;
  @override
  Future<HistoryWidgetLaunch?> takeLaunch() async {
    takes++;
    await delay?.future;
    if (error != null) throw error!;
    final result = pending;
    pending = null;
    return result;
  }

  void click(int sequence,
      {String session = '12345678-1234-1234-1234-123456789abc'}) {
    pending = HistoryWidgetLaunch(
        eventId: '$session/$sequence',
        identity: HistoryWidgetIdentity(
            type: 5, sourceKey: 'nhentai', target: '$sequence'));
    listener?.call();
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'cold click stays native until initialization, navigation and auth are ready',
      () async {
    final platform = _Platform()..click(1);
    var ready = false;
    final opened = <int>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => ready,
        open: (work) async => opened.add(work.launch.sequence));
    controller.start();
    controller.start();
    await _settle();
    expect(platform.takes, 0);
    expect(opened, isEmpty);
    ready = true;
    controller.readinessChanged();
    await _settle();
    expect(opened, [1]);
    controller.readinessChanged();
    await _settle();
    expect(opened, [1]);
    await controller.close();
    expect(platform.listener, isNull);
  });

  test('1000 hot clicks keep one active and only the newest waiting work',
      () async {
    final platform = _Platform()..click(1);
    final release = Completer<void>();
    final started = <HistoryWidgetLaunchWork>[];
    var concurrent = 0, maximum = 0;
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => true,
        open: (work) async {
          started.add(work);
          concurrent++;
          if (concurrent > maximum) maximum = concurrent;
          if (work.launch.sequence == 1) await release.future;
          concurrent--;
        });
    controller.start();
    await _settle();
    for (var i = 2; i <= 1000; i++) {
      platform.click(i);
    }
    await _settle();
    expect(started.map((work) => work.launch.sequence), [1]);
    expect(started.first.isCurrent, isFalse);
    release.complete();
    await _settle();
    expect(started.map((work) => work.launch.sequence), [1, 1000]);
    expect(maximum, 1);
    expect(platform.takes, lessThanOrEqualTo(3));
    await controller.close();
  });

  for (final replace in [false, true]) {
    test('auth/lifecycle interruption retains latest click; replace=$replace',
        () async {
      final platform = _Platform()..click(1);
      var ready = true;
      final release = Completer<void>();
      final work = <HistoryWidgetLaunchWork>[];
      final controller = HistoryWidgetLaunchController(
          platform: platform,
          isReady: () => ready,
          open: (value) async {
            work.add(value);
            if (work.length == 1) await release.future;
          });
      controller.start();
      await _settle();
      ready = false;
      controller.readinessChanged();
      if (replace) platform.click(2);
      release.complete();
      await _settle();
      expect(work.first.isCurrent, isFalse);
      expect(work.length, 1);
      ready = true;
      controller.readinessChanged();
      await _settle();
      expect(work.map((value) => value.launch.sequence), [1, replace ? 2 : 1]);
      await controller.close();
    });
  }

  test(
      'duplicate, older and foreign process events do not replay a consumed click',
      () async {
    final platform = _Platform()..click(3);
    final opened = <int>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => true,
        open: (work) async => opened.add(work.launch.sequence));
    controller.start();
    await _settle();
    for (final sequence in [3, 2, 1]) {
      platform.click(sequence);
      await _settle();
    }
    platform.click(4, session: 'aaaaaaaa-1234-1234-1234-123456789abc');
    await _settle();
    platform.click(4);
    await _settle();
    expect(opened, [3, 4]);
    await controller.close();
  });

  test('final currency check waits for a concurrent native take', () async {
    final platform = _Platform()..click(1);
    final ready = Completer<void>();
    final outcomes = <bool>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => true,
        open: (work) async {
          if (work.launch.sequence == 1) {
            await ready.future;
            outcomes.add(await work.checkCurrent());
          }
        });
    controller.start();
    await _settle();
    platform.delay = Completer<void>();
    platform.click(2);
    ready.complete();
    await _settle();
    expect(outcomes, isEmpty);
    platform.delay!.complete();
    await _settle();
    expect(outcomes, [false]);
    await controller.close();
  });

  test('bridge/handler errors do not poison future clicks', () async {
    final platform = _Platform()..error = StateError('fixture');
    final opened = <int>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => true,
        open: (work) async {
          opened.add(work.launch.sequence);
          if (work.launch.sequence == 1) throw StateError('fixture');
        });
    controller.start();
    await _settle();
    platform.error = null;
    platform.click(1);
    await _settle();
    platform.click(2);
    await _settle();
    expect(opened, [1, 2]);
    await controller.close();
  });

  test(
      'an unlocked in-flight navigation still takes newer clicks while routes are transitioning',
      () async {
    final platform = _Platform()..click(1);
    var ready = true;
    final release = Completer<void>();
    final started = <HistoryWidgetLaunchWork>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => ready,
        isAllowed: () => true,
        open: (work) async {
          started.add(work);
          if (work.launch.sequence == 1) await release.future;
        });
    controller.start();
    await _settle();
    ready = false;
    platform.click(2);
    await _settle();
    expect(started.first.isCurrent, isFalse);
    expect(platform.pending, isNull);
    release.complete();
    await _settle();
    expect(started.length, 1);
    ready = true;
    controller.readinessChanged();
    await _settle();
    expect(started.map((work) => work.launch.sequence), [1, 2]);
    await controller.close();
  });

  test('closing isolates delayed platform replies and releases the handler',
      () async {
    final platform = _Platform()
      ..delay = Completer<void>()
      ..click(1);
    final opened = <int>[];
    final controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => true,
        open: (work) async => opened.add(work.launch.sequence));
    controller.start();
    await _settle();
    final closed = controller.close();
    platform.delay!.complete();
    await closed;
    platform.click(2);
    controller.readinessChanged();
    await _settle();
    expect(opened, isEmpty);
    expect(platform.listener, isNull);
  });
}
