import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/tools/translations.dart';

class _LoadingHarness extends StatefulWidget {
  const _LoadingHarness(this.loader);

  final Future<Res<int>> Function() loader;

  @override
  State<_LoadingHarness> createState() => _LoadingHarnessState();
}

class _LoadingHarnessState extends LoadingState<_LoadingHarness, int> {
  @override
  Future<Res<int>> loadData() => widget.loader();

  @override
  Widget buildContent(BuildContext context, int data) => Text('$data');
}

void main() {
  setUpAll(() {
    AppTranslation.translations = const {};
  });

  test('close is safe before the navigator callback is installed', () async {
    final controller = LoadingDialogController();
    var calls = 0;

    controller.close();
    controller.closeDialog = () => calls++;
    await Future<void>.delayed(Duration.zero);

    expect(controller.closed, isTrue);
    expect(calls, 1);
  });

  test('close invokes the navigator callback only once', () {
    final controller = LoadingDialogController();
    var calls = 0;
    controller.closeDialog = () => calls++;

    controller.close();
    controller.close();

    expect(calls, 1);
  });

  testWidgets('late loading result is ignored after disposal', (tester) async {
    final response = Completer<Res<int>>();
    await tester.pumpWidget(MaterialApp(
      home: _LoadingHarness(() => response.future),
    ));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    response.complete(const Res(1));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('NetworkError retry clears an open circuit and hides internals',
      (tester) async {
    final policy = SourceNetworkPolicy.instance;
    addTearDown(policy.reset);
    policy.configure(
      'ui-retry',
      const SourceNetworkConfig(
        minInterval: Duration.zero,
        failureThreshold: 1,
        circuitCooldown: Duration(minutes: 1),
      ),
    );
    final lease = await policy.beforeRequest(RequestOptions(
      path: 'https://fixture.test',
      extra: {'sourceKey': 'ui-retry'},
    ));
    policy.reportFailure(lease, const SocketException('offline'));
    expect(
        (policy.diagnosticSummary()['ui-retry'] as Map)['state'], 'open');

    var retried = false;
    await tester.pumpWidget(MaterialApp(
      home: NetworkError(
        message: 'Error: SourceNetworkException(circuitOpen)',
        retry: () => retried = true,
        withAppbar: false,
      ),
    ));
    expect(find.textContaining('circuitOpen'), findsNothing);
    expect(find.text('网络不稳定或源暂不可达，请稍后重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retried, isTrue);
    expect(
        (policy.diagnosticSummary()['ui-retry'] as Map)['state'], 'healthy');
  });

  testWidgets('LoadingState retry clears an open circuit', (tester) async {
    final policy = SourceNetworkPolicy.instance;
    addTearDown(policy.reset);
    policy.configure(
      'ui-loading',
      const SourceNetworkConfig(
        minInterval: Duration.zero,
        failureThreshold: 1,
        circuitCooldown: Duration(minutes: 1),
      ),
    );
    final lease = await policy.beforeRequest(RequestOptions(
      path: 'https://fixture.test',
      extra: {'sourceKey': 'ui-loading'},
    ));
    policy.reportFailure(lease, const SocketException('offline'));

    await tester.pumpWidget(MaterialApp(
      home: _LoadingHarness(() async => const Res<int>.error('failed')),
    ));
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(
        (policy.diagnosticSummary()['ui-loading'] as Map)['state'], 'healthy');
    expect(find.text('Retry'), findsOneWidget);
  });
}
